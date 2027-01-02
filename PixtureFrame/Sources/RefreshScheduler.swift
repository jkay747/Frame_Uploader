import AppKit
import Foundation
import os
import ServiceManagement

/// Refreshes connected albums on each TV's schedule while the app is running.
///
/// The check runs once a minute and again shortly after the Mac wakes, so a refresh that came due
/// while the Mac was asleep (or the app was closed) runs at the next opportunity, once.
/// If a refresh can't reach a TV, it's retried every 30 minutes, up to three times.
///
/// Every TV has its own schedule, day plan and albums. Only TVs at the location the Mac is at now
/// (see `TVStore`) are refreshed; the others wait until the Mac is back on their network. TVs at a location
/// that hasn't been unlocked aren't refreshed at all.
///
/// With the day schedule on, each refresh puts only today's albums on the TV, and the day's change
/// time is a refresh of its own: today's albums go up, the others come off, and the slideshow starts.
@MainActor
final class RefreshScheduler: ObservableObject {
    /// The soonest refresh of any TV here.
    @Published private(set) var nextRun: Date?
    @Published private(set) var nextRuns: [UUID: Date] = [:]
    @Published private(set) var isRefreshing = false
    /// The most recent result, for the menu bar.
    @Published private(set) var lastRunSummary: String?
    @Published private(set) var lastRunSummaries: [UUID: String] = [:]

    private weak var coordinator: UploadCoordinator?
    private let store = SourceStore.shared
    private let tvStore = TVStore.shared
    private let defaults = UserDefaults.standard
    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "refresh")
    private var loop: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private var retries: [UUID: Retry] = [:]

    private struct Retry {
        var at: Date?
        var left = RefreshScheduler.maxRetries
    }

    nonisolated private static let maxRetries = 3
    private static let retryDelay: TimeInterval = 30 * 60

    /// The app-wide switch for automatic refreshes.
    var isEnabled: Bool {
        defaults.bool(forKey: SettingsKey.autoRefreshEnabled)
    }

    func isEnabled(for tv: FrameTV) -> Bool {
        isEnabled && hasWork(tv)
    }

    /// The TV (or a frame following its schedule) has something to put up or take down:
    /// connected albums, or a Guest showcase to show or take off.
    private func hasWork(_ tv: FrameTV) -> Bool {
        let reachable = !tv.host.isEmpty || !DisplayStore.shared.followers(of: tv.id).isEmpty
        let content = !store.autoRefreshSources(for: tv.id).isEmpty
            || Guests.shared.mode(for: tv) != .home
            || store.existingGuestSource(for: tv.id) != nil
        return reachable && content
    }

    /// Call when a location's mode (Home, Guest, Party) or its photos change: its TVs change over right away
    /// if the Mac is there, else when it's back.
    func guestModeChanged(at locationID: UUID) {
        guard tvStore.unlockedTVsHere.contains(where: { $0.locationID == locationID }) else {
            updateNextRun()
            Task { await Guests.shared.syncParties() }
            return
        }
        for tv in tvStore.unlockedTVsHere {
            retries[tv.id] = nil
        }
        updateNextRun()
        Task {
            // The guest upload page runs only in Party mode.
            await Guests.shared.syncParties()
            // First of all: the family's calendar comes off before guests see anything.
            await checkMorningScreen()
            await refreshNow(showSummary: false)
            await checkHostTitleCard()
        }
    }

    private func guestModeChangeDue(_ tv: FrameTV) -> Bool {
        (tv.defaults.string(forKey: SettingsKey.appliedGuestMode) ?? FrameMode.home.rawValue) != Guests.shared.mode(for: tv).rawValue
    }

    /// TVs whose albums refresh on a schedule from where the Mac is now.
    var scheduledTVs: [FrameTV] {
        tvStore.unlockedTVsHere.filter(isEnabled(for:))
    }

    func start(with coordinator: UploadCoordinator) {
        guard loop == nil else { return }
        self.coordinator = coordinator
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: .seconds(60))
            }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // Give Wi-Fi a moment to reconnect, then see where we are before talking to a TV.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(45))
                await TVStore.shared.checkNetwork()
                await self?.tick()
            }
        }
    }

    /// Call when a TV's schedule or albums change, or the on/off switch does (nil: the active TV).
    /// Counting restarts from now, so "every hour" means an hour from this change.
    func scheduleChanged(for tvID: UUID? = nil) {
        let tv = tvStore.tv(tvID) ?? tvStore.activeTV
        setAnchor(Date(), for: tv)
        retries[tv.id] = nil
        updateNextRun()
    }

    /// Call when a TV's day schedule or an album's days change (nil: the active TV).
    /// Today's albums go on the TV at the next check.
    func dayPlanChanged(for tvID: UUID? = nil) {
        let tv = tvStore.tv(tvID) ?? tvStore.activeTV
        tv.defaults.removeObject(forKey: SettingsKey.appliedScheduleDay)
        retries[tv.id] = nil
        updateNextRun()
        Task { await tick() }
    }

    /// The active TV's albums on the TV today under its day schedule, or nil if that's off.
    var todaysAlbums: (weekday: Int, sources: [PhotoSource], shuffled: Bool)? {
        todaysAlbums(for: tvStore.activeTV)
    }

    func todaysAlbums(for tv: FrameTV) -> (weekday: Int, sources: [PhotoSource], shuffled: Bool)? {
        let day = DaySchedule.current(tv.defaults)
        guard day.enabled else { return nil }
        let weekday = day.activeWeekday(at: Date())
        return (weekday, store.autoRefreshSources(for: tv.id).filter { $0.isScheduled(on: weekday) }, day.shuffles(on: weekday))
    }

    /// Refreshes every album marked for automatic refresh, right now: on these TVs, or on every TV
    /// here that has some.
    func refreshNow(showSummary: Bool = true, tvIDs: [UUID]? = nil) async {
        let tvs = tvIDs.map { ids in ids.compactMap { tvStore.tv($0) } } ?? tvStore.unlockedTVsHere
        for tv in tvs where hasWork(tv) {
            if tvStore.isLocked(tv) {
                record(LocationLockedError(location: tvStore.location(tv.locationID)?.name ?? tv.name).localizedDescription, for: tv)
                continue
            }
            await run(tv, showSummary: showSummary && tvs.count == 1)
        }
    }

    // MARK: - Internals

    private func anchor(for tv: FrameTV) -> Date? {
        let seconds = tv.defaults.double(forKey: SettingsKey.lastScheduledRefresh)
        return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
    }

    private func setAnchor(_ date: Date, for tv: FrameTV) {
        tv.defaults.set(date.timeIntervalSince1970, forKey: SettingsKey.lastScheduledRefresh)
    }

    private func updateNextRun() {
        var runs: [UUID: Date] = [:]
        for tv in scheduledTVs {
            runs[tv.id] = nextRun(for: tv)
        }
        nextRuns = runs
        nextRun = runs.values.min()
    }

    private func nextRun(for tv: FrameTV) -> Date {
        let tvDefaults = tv.defaults
        let start: Date
        if let saved = anchor(for: tv) {
            start = saved
        } else {
            start = Date()
            setAnchor(start, for: tv)
        }
        var candidates = [RefreshSchedule.current(tvDefaults).nextRun(after: start)]
        let retryAt = retries[tv.id]?.at
        if let retryAt { candidates.append(retryAt) }
        if guestModeChangeDue(tv), retryAt == nil {
            candidates.append(Date())
        }
        let day = DaySchedule.current(tvDefaults)
        if day.enabled, Guests.shared.mode(for: tv) == .home {
            if dayChangeDue(day, tv: tv), retryAt == nil {
                candidates.append(Date())
            } else {
                candidates.append(day.nextChange(after: Date()))
            }
        }
        return candidates.min() ?? start
    }

    /// Today's albums haven't been put on this TV yet.
    private func dayChangeDue(_ day: DaySchedule, tv: FrameTV) -> Bool {
        tv.defaults.string(forKey: SettingsKey.appliedScheduleDay) != day.dayKey(at: Date())
    }

    private func tick() async {
        updateNextRun()
        // Before the refreshes: a mode change takes it off before the guests' pictures go up.
        await checkMorningScreen()
        let now = Date()
        for tv in scheduledTVs {
            guard let due = nextRuns[tv.id], now >= due else { continue }
            await run(tv, showSummary: false)
        }
        await checkHostTitleCard()
        checkSavedPictures()
    }

    /// Reads what's on the TVs that answer, for showing it later without them. Runs on its own, so it never
    /// holds up a refresh, and stops if one starts.
    func checkSavedPictures() {
        TVPhotoSync.shared.check(tvStore.tvs.filter { tvStore.reachable.contains($0.id) }) { [weak self] in
            guard let self, let coordinator = self.coordinator else { return true }
            return coordinator.isBusy || self.isRefreshing || TVPhotoBrowser.shared.phase != .idle
        }
    }

    /// The morning calendar and Kay2-dos: up, kept current, or taken down. Only between refreshes and
    /// uploads, like the title card.
    func checkMorningScreen() async {
        guard let coordinator, !coordinator.isBusy, !isRefreshing else { return }
        await MorningScreen.shared.check(tvStore.unlockedTVsHere)
    }

    /// Host mode's title card: up, still waiting for the guest, or done. Only between refreshes and uploads,
    /// so it never talks to a TV at the same time as they do.
    func checkHostTitleCard() async {
        guard let coordinator, !coordinator.isBusy, !isRefreshing else { return }
        await HostTitleCard.shared.check(tvStore.unlockedTVsHere)
    }

    private func run(_ tv: FrameTV, showSummary: Bool) async {
        guard let coordinator, !isRefreshing else { return }
        // A manual upload is running: try again at the next check.
        guard !coordinator.isBusy else { return }
        let name = tvStore.hasSeveralTVs ? "\(tv.name): " : ""
        let hasTV = !tv.host.isEmpty
        let followers = DisplayStore.shared.followers(of: tv.id)
        guard hasTV || !followers.isEmpty else {
            record(String(localized: "\(name)This TV isn't set up yet."), for: tv)
            return
        }
        let albums = store.autoRefreshSources(for: tv.id)
        let mode = Guests.shared.mode(for: tv)
        let guestOn = mode != .home
        let modeChanged = guestModeChangeDue(tv)

        let tvDefaults = tv.defaults
        let day = DaySchedule.current(tvDefaults)
        let startedAt = Date()
        let refreshing: [PhotoSource]
        var clearing: [PhotoSource] = []
        var slideshow: DaySlideshow?
        if guestOn {
            // Guest or Party mode: the showcase goes up, shuffled, and the family's albums come off.
            // Switching Guest <-> Party swaps the showcase's photos.
            refreshing = [store.guestSource(for: tv.id)]
            clearing = albums
            slideshow = DaySlideshow(shuffle: true, isNewDay: modeChanged)
        } else {
            if day.enabled {
                let weekday = day.activeWeekday(at: startedAt)
                refreshing = albums.filter { $0.isScheduled(on: weekday) }
                clearing = albums.filter { !$0.isScheduled(on: weekday) }
                slideshow = DaySlideshow(shuffle: day.shuffles(on: weekday), isNewDay: dayChangeDue(day, tv: tv) || modeChanged)
            } else {
                refreshing = albums
            }
            // Back in Home mode: the Guest showcase comes off. Cheap when it isn't on the TV.
            if let guest = store.existingGuestSource(for: tv.id) { clearing.append(guest) }
        }
        guard !refreshing.isEmpty || !clearing.isEmpty else { return }

        isRefreshing = true
        log.info("Refreshing \(refreshing.count) connected album(s) on \(tv.name, privacy: .public), taking \(clearing.count) off for the day")
        var succeeded = true
        if hasTV {
            succeeded = await coordinator.refresh(
                refreshing.map(\.id),
                clearing: clearing.map(\.id),
                clearingNote: guestOn ? String(localized: "Off the TV while \(mode.title) mode is on.") : nil,
                slideshow: slideshow,
                showSummary: showSummary
            )
        }
        // A refresh can turn the slideshow back on; a title card still waiting for the guest goes back up.
        if hasTV { await HostTitleCard.shared.repin(tv) }
        // Frames that follow this TV get the same photos. Their problems (a Fraimic asleep, say)
        // show in the Other Frames window and don't make the TV retry, unless there's no TV.
        if !followers.isEmpty {
            let fed = await coordinator.feedFollowers(of: tv.id, sourceIDs: refreshing.map(\.id))
            if !hasTV { succeeded = fed }
        }
        // The same goes for the morning screen, on the TV and the frames that follow it.
        await MorningScreen.shared.repin(tv, displays: followers)
        isRefreshing = false
        var retry = retries[tv.id] ?? Retry()
        // Today's albums are up. If the TV couldn't be reached, retries below keep trying,
        // and once they run out the day isn't tried again until the next refresh or change time.
        if succeeded || retry.left == 0 {
            if day.enabled, !guestOn {
                tvDefaults.set(day.dayKey(at: startedAt), forKey: SettingsKey.appliedScheduleDay)
            }
            tvDefaults.set(mode.rawValue, forKey: SettingsKey.appliedGuestMode)
        }

        setAnchor(Date(), for: tv)
        if succeeded {
            retries[tv.id] = nil
            record(String(localized: "\(name)Last refresh: \(Date().formatted(date: .abbreviated, time: .shortened))"), for: tv)
        } else if retry.left > 0 {
            retry.left -= 1
            let retryAt = Date().addingTimeInterval(Self.retryDelay)
            retry.at = retryAt
            retries[tv.id] = retry
            if RefreshSchedule.current(tvDefaults).nextRun(after: Date()) < retryAt {
                record(String(localized: "\(name)The last refresh had problems; trying again at the next refresh."), for: tv)
            } else {
                record(String(localized: "\(name)The last refresh had problems; trying again in 30 minutes."), for: tv)
            }
        } else {
            retries[tv.id] = nil
            record(String(localized: "\(name)The last refresh had problems. See Connected Albums for details."), for: tv)
        }
        updateNextRun()
    }

    private func record(_ summary: String, for tv: FrameTV) {
        lastRunSummaries[tv.id] = summary
        lastRunSummary = summary
    }
}

/// Starting the app when the user logs in, so scheduled refreshes keep happening.
enum LoginItem {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// Returns an explanation if macOS refused.
    static func setEnabled(_ enabled: Bool) -> String? {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return nil
        } catch {
            return String(localized: "macOS didn't allow this (\(error.localizedDescription)). Move PixtureFrame to your Applications folder and try again, or add it under System Settings › General › Login Items.")
        }
    }
}
