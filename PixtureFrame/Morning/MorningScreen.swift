import AppKit
import Foundation
import os

/// The morning screen (Pro): the day's calendar and Kay2-dos on the frames, between two times each
/// morning. Then the frames go back to their pictures.
///
/// On a Frame TV it's one picture put up on its own with the slideshow off, like Host mode's title card.
/// While it's up the app looks once a minute: a changed calendar or a ticked-off Kay2-do swaps in a new
/// picture, and picking another picture on the TV puts it away until tomorrow. It never interrupts someone
/// watching TV: it waits for Art Mode. Fraimic and Meural frames show it in place of their rotation.
///
/// It's only ever up in Home mode. Switching to Guest or Party takes it off before anything else happens,
/// so visitors don't see the family's day.
///
/// What's up where is kept in each TV's settings store and, for other frames, in morning.json, so a
/// screen left up when the app quit is taken down at the next launch.
@MainActor
final class MorningScreen: ObservableObject {
    static let shared = MorningScreen()

    /// In UserDefaults.standard too, so the menu bar item and the app delegate can follow it.
    nonisolated static let onKey = "morningScreenOn"

    @Published var settings = MorningSettings() {
        didSet {
            guard settings != oldValue else { return }
            UserDefaults.standard.set(settings.enabled, forKey: Self.onKey)
            save()
        }
    }

    /// What happened last on each TV or frame, for the window.
    @Published private(set) var status: [UUID: String] = [:]
    /// Something missing from the screen, e.g. no calendar permission.
    @Published private(set) var problem: String?

    /// The picture on a Fraimic or Meural.
    private struct OnDisplay: Codable {
        var itemID: String
        var content: String
        /// The picture to go back to.
        var previous: String?
        /// It got there. Until then it's tried again each minute.
        var shown = false
    }

    private struct Saved: Codable {
        var settings: MorningSettings
        var displays: [UUID: OnDisplay]
    }

    private enum Key {
        static let contentID = "morningContentID"
        static let content = "morningContent"
        static let previousID = "morningPreviousID"
        /// The day someone put it away on the TV.
        static let dismissedDay = "morningDismissedDay"
    }

    private var onDisplays: [UUID: OnDisplay] = [:]
    private var checking = false
    private var checkingDisplays = false
    /// After a TV can't be reached, the network isn't searched for it again until then.
    private var retryAt: [UUID: Date] = [:]
    private static let retryDelay: TimeInterval = 5 * 60

    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "morning")
    private static let fileURL = AppSupport.directory.appendingPathComponent("morning.json")

    init() {
        if let data = try? Data(contentsOf: Self.fileURL), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            settings = saved.settings
            onDisplays = saved.displays
        }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(Saved(settings: settings, displays: onDisplays)) else { return }
        try? data.write(to: Self.fileURL, options: .atomic)
    }

    var style: HostCardStyle { HostCardStyle(rawValue: settings.style) ?? .light }

    /// The kinds of frame that can show it: the ones where this Mac picks the picture. A web feed could
    /// too, but its pictures are on a public link, which is no place for someone's calendar.
    static func supports(_ display: SavedDisplay) -> Bool {
        display.kind == .fraimic || display.kind == .meural
    }

    func isChosen(_ tv: FrameTV) -> Bool {
        settings.tvIDs?.contains(tv.id) ?? true
    }

    /// The rotation leaves this frame alone while the morning screen is on it.
    func holds(_ displayID: UUID) -> Bool {
        onDisplays[displayID] != nil
    }

    /// The morning screen is on this TV, so its slideshow stays off.
    func isUp(on tv: FrameTV) -> Bool {
        tv.defaults.string(forKey: Key.contentID) != nil
    }

    /// Guests never see the family's calendar: only where the mode is Home.
    private func mayShow(on tv: FrameTV) -> Bool {
        window(at: Date()) != nil && Guests.shared.mode(for: tv) == .home
    }

    private func mayShow(on display: SavedDisplay) -> Bool {
        window(at: Date()) != nil && Guests.shared.mode(for: display) == .home
    }

    private func window(at now: Date) -> DateInterval? {
        guard Premium.isUnlocked else { return nil }
        return settings.activeWindow(at: now)
    }

    // MARK: - What's on it

    /// Today's screen as it would look now, or nil if there's nothing it could show.
    func agenda(now: Date = Date()) async -> MorningAgenda? {
        let window = settings.window(on: now) ?? DateInterval(start: Calendar.current.startOfDay(for: now), duration: 86_400)
        var problems: [String] = []
        var events: [MorningEvent]?
        if settings.showCalendar {
            if let found = CalendarAccess.shared.events(on: now, calendarIDs: settings.calendarIDs) {
                events = MorningEvent.forDay(found, window: window)
            } else {
                problems.append(String(localized: "PixtureFrame doesn't have access to your calendars."))
            }
        }
        var tasks: [Kay2DoTask]?
        if settings.showTasks {
            do {
                let open = try await Kay2DoAccount.shared.openTasks()
                tasks = Kay2DoTask.forMorning(
                    open, scope: settings.taskScope, onlyMine: settings.onlyMyTasks,
                    userID: Kay2DoAccount.shared.userID ?? "", now: now
                )
            } catch {
                problems.append(String(localized: "Kay2-dos: \(error.localizedDescription)"))
            }
        }
        problem = problems.isEmpty ? nil : problems.joined(separator: " ")
        guard events != nil || tasks != nil else { return nil }
        return MorningAgenda.make(window: window, events: events, tasks: tasks, showLocations: settings.showLocations, now: now)
    }

    /// Changes when what's drawn does.
    private static func contentKey(_ agenda: MorningAgenda, style: HostCardStyle) -> String {
        var parts = [style.rawValue, agenda.heading, agenda.date]
        for section in agenda.sections {
            parts += [section.title, section.note ?? ""]
            for row in section.rows {
                parts += [row.lead, row.title, row.detail ?? "", row.color.map(String.init) ?? "", row.isStarred ? "*" : ""]
            }
        }
        return PhotoLoader.fingerprint(of: Data(parts.joined(separator: "\u{1F}").utf8))
    }

    // MARK: - Checking

    /// Puts the screen up, keeps it current, or takes it down. Call when nothing else is talking to the TVs.
    func check(_ tvs: [FrameTV]) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }

        let now = Date()
        var agenda: MorningAgenda?
        if window(at: now) != nil { agenda = await self.agenda(now: now) }
        for tv in tvs where !tv.host.isEmpty {
            // Asked again for each frame: the mode or the settings can change while a TV is answering.
            let wanted = mayShow(on: tv) && isChosen(tv)
            // An AI agent's answer on the TV isn't someone putting the morning screen away; it goes back after it.
            if wanted, AgentDisplay.shared.isShowing(on: tv.id) { continue }
            await check(tv, agenda: wanted ? agenda : nil, wanted: wanted)
        }
        // On its own: a sleeping Fraimic can take minutes to give up on, and the TVs shouldn't wait for it.
        Task { await checkDisplays(agenda) }
    }

    private func checkDisplays(_ agenda: MorningAgenda?) async {
        guard !checkingDisplays else { return }
        checkingDisplays = true
        defer { checkingDisplays = false }
        for display in DisplayStore.shared.displays where Self.supports(display) {
            let wanted = mayShow(on: display) && settings.displayIDs.contains(display.id)
            if wanted, AgentDisplay.shared.isShowing(on: display.id) { continue }
            await check(display, agenda: wanted ? agenda : nil, wanted: wanted)
        }
        // Frames removed from the app.
        let known = Set(DisplayStore.shared.displays.map(\.id))
        if onDisplays.keys.contains(where: { !known.contains($0) }) {
            onDisplays = onDisplays.filter { known.contains($0.key) }
            save()
        }
    }

    /// The user asked to see it now, e.g. after putting it away by picking another picture.
    func forgetDismissals() {
        for tv in TVStore.shared.tvs { tv.defaults.removeObject(forKey: Key.dismissedDay) }
        retryAt = [:]
    }

    /// After a refresh: it may have started the slideshow or shown a new picture, so the screen goes back up.
    func repin(_ tv: FrameTV, displays: [SavedDisplay]) async {
        guard mayShow(on: tv) else { return }
        if isChosen(tv), let contentID = tv.defaults.string(forKey: Key.contentID) {
            do {
                try await withTarget(tv) { target in
                    guard (try? await target.artModeIsOn()) != false else { return }
                    try await target.setSlideshow(minutes: 0, shuffle: false)
                    try await target.show(contentID)
                }
            } catch {
                log.error("Couldn't put the morning screen back on \(tv.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        for display in displays {
            guard let up = onDisplays[display.id], let current = DisplayStore.shared.display(display.id),
                  current.currentItemID != up.itemID, current.pendingItemID != up.itemID
            else { continue }
            // The refresh's new picture is what to go back to afterwards.
            onDisplays[display.id]?.previous = current.currentItemID
            save()
            Task { await DisplayStore.shared.show(up.itemID, on: display.id) }
        }
    }

    // MARK: - Frame TVs

    private func check(_ tv: FrameTV, agenda: MorningAgenda?, wanted: Bool) async {
        let defaults = tv.defaults
        let contentID = defaults.string(forKey: Key.contentID)
        let today = MorningSettings.dayKey(Date())
        guard wanted, defaults.string(forKey: Key.dismissedDay) != today else {
            if let contentID { await takeDown(tv, contentID: contentID) }
            return
        }
        // Nothing could be read just now: leave what's up as it is.
        guard let agenda else { return }
        let content = Self.contentKey(agenda, style: style)

        // A quick look first: an unreachable TV is asleep, and gets the screen when it wakes.
        let target = SamsungFrameTarget(tvID: tv.id)
        let answers = await target.isReachable() == true
        if contentID != nil {
            guard answers else { return }
        } else if !answers {
            if let at = retryAt[tv.id], Date() < at { return }
        }
        do {
            if answers {
                try await target.connectAtSavedAddress()
            } else {
                try await target.prepare()
            }
            do {
                try await update(tv, contentID: contentID, agenda: agenda, content: content, today: today, using: target)
                await target.finish()
                retryAt[tv.id] = nil
            } catch {
                await target.finish()
                throw error
            }
        } catch {
            retryAt[tv.id] = Date().addingTimeInterval(Self.retryDelay)
            status[tv.id] = String(localized: "Couldn't put the morning screen on the TV: \(error.localizedDescription) Trying again.")
            log.error("Morning screen on \(tv.name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func update(
        _ tv: FrameTV, contentID: String?, agenda: MorningAgenda, content: String, today: String, using target: SamsungFrameTarget
    ) async throws {
        // Each on its own: older firmware may not answer one of them.
        guard (try? await target.artModeIsOn()) != false else {
            status[tv.id] = String(localized: "Someone's using the TV. The morning screen waits for Art Mode.")
            return
        }
        let current = try? await target.currentItemID()
        let defaults = tv.defaults
        if let contentID, let current, current != contentID {
            // Someone picked another picture: they're done with it for today.
            defaults.set(today, forKey: Key.dismissedDay)
            try? await target.remove([contentID])
            clear(tv)
            await restoreSlideshow(tv, previous: nil, using: target)
            status[tv.id] = String(localized: "Put away on the TV at \(Self.time()). It's back tomorrow.")
            log.info("Morning screen put away on \(tv.name, privacy: .public)")
            return
        }
        guard contentID == nil || defaults.string(forKey: Key.content) != content else { return }
        guard let jpeg = MorningCardRenderer.data(agenda, style: style, type: .jpeg) else {
            log.error("Couldn't draw the morning screen")
            return
        }
        let newID = try await target.send(.jpeg(jpeg), name: String(localized: "Morning screen"))
        // The mode can change during the upload: a family calendar mustn't go up in front of guests.
        guard mayShow(on: tv) else {
            try? await target.remove([newID])
            return
        }
        if contentID == nil, let current { defaults.set(current, forKey: Key.previousID) }
        defaults.set(newID, forKey: Key.contentID)
        defaults.set(content, forKey: Key.content)
        try await target.setSlideshow(minutes: 0, shuffle: false)
        try await target.show(newID)
        if let contentID { try? await target.remove([contentID]) }
        status[tv.id] = String(localized: "On the TV, updated at \(Self.time()).")
        log.info("Morning screen up on \(tv.name, privacy: .public) (\(newID, privacy: .public))")
    }

    private func takeDown(_ tv: FrameTV, contentID: String) async {
        guard await SamsungFrameTarget(tvID: tv.id).isReachable() == true else { return }
        do {
            try await withTarget(tv) { target in
                let previous = tv.defaults.string(forKey: Key.previousID)
                let artMode = try? await target.artModeIsOn()
                let current = try? await target.currentItemID()
                // Bring the earlier picture back only if the morning screen is what's showing: selecting
                // a picture would pull someone out of what they're watching.
                let showing = artMode != false && (current ?? contentID) == contentID
                await restoreSlideshow(tv, previous: showing ? previous : nil, using: target)
                try await target.remove([contentID])
            }
            clear(tv)
            status[tv.id] = nil
            log.info("Morning screen off \(tv.name, privacy: .public)")
        } catch {
            // Tried again at the next check.
            log.info("Couldn't take the morning screen off \(tv.name, privacy: .public) yet: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Back to the TV's own slideshow settings (today's, with albums by day), and the picture from before.
    private func restoreSlideshow(_ tv: FrameTV, previous: String?, using target: SamsungFrameTarget) async {
        // In Guest and Party mode the refresh that follows picks the picture and the slideshow.
        guard Guests.shared.mode(for: tv) == .home else { return }
        if let previous { try? await target.show(previous) }
        let options = UploadOptions.current(for: tv)
        let day = DaySchedule.current(tv.defaults)
        if day.enabled {
            try? await target.setSlideshow(minutes: options.slideshowMinutes, shuffle: day.shuffles(on: day.activeWeekday(at: Date())))
        } else if options.slideshowEnabled {
            try? await target.setSlideshow(minutes: options.slideshowMinutes, shuffle: options.slideshowShuffle)
        }
    }

    private func withTarget(_ tv: FrameTV, _ work: (SamsungFrameTarget) async throws -> Void) async throws {
        let target = SamsungFrameTarget(tvID: tv.id)
        try await target.connectAtSavedAddress()
        do {
            try await work(target)
            await target.finish()
        } catch {
            await target.finish()
            throw error
        }
    }

    private func clear(_ tv: FrameTV) {
        for key in [Key.contentID, Key.content, Key.previousID] { tv.defaults.removeObject(forKey: key) }
    }

    // MARK: - Fraimic and Meural

    private func check(_ display: SavedDisplay, agenda: MorningAgenda?, wanted: Bool) async {
        let store = DisplayStore.shared
        let up = onDisplays[display.id]
        guard wanted else {
            if let up { await takeDown(display, up) }
            return
        }
        guard let agenda else { return }
        // E Ink has six colours: dark ink on white reads far better than a dithered dark background.
        let style = display.kind == .fraimic ? .light : self.style
        let content = Self.contentKey(agenda, style: style) + display.renderSpec.key
        if let up, up.content == content {
            // Already sent. If the frame didn't answer then, try again (a sleeping Fraimic has it queued).
            guard !up.shown, display.pendingItemID != up.itemID else { return }
            if display.currentItemID == up.itemID {
                onDisplays[display.id]?.shown = true
                save()
            } else {
                await show(up.itemID, on: display)
            }
            return
        }
        do {
            let spec = display.renderSpec
            guard let png = MorningCardRenderer.data(agenda, style: style, size: spec.size, type: .png) else { return }
            let image = try await Task.detached(priority: .utility) {
                try PhotoProcessor.shared.makeImage(from: png, spec: spec)
            }.value
            guard mayShow(on: display) else { return }
            let target = store.makeTarget(for: display)
            try await target.prepare()
            let itemID = try await target.send(image, name: String(localized: "Morning screen"))
            // Not in the frame's send history, so its rotation never picks it.
            onDisplays[display.id] = OnDisplay(
                itemID: itemID, content: content,
                previous: up?.previous ?? display.pendingItemID ?? display.currentItemID
            )
            save()
            await show(itemID, on: display)
            if let up { try? await target.remove([up.itemID]) }
        } catch {
            status[display.id] = String(localized: "Couldn't make the morning screen for \(display.name): \(error.localizedDescription)")
            log.error("Morning screen for \(display.name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func show(_ itemID: String, on display: SavedDisplay) async {
        let store = DisplayStore.shared
        if await store.show(itemID, on: display.id) {
            onDisplays[display.id]?.shown = true
            save()
            status[display.id] = String(localized: "On \(display.name), updated at \(Self.time()).")
        } else {
            status[display.id] = store.statusLines[display.id]
        }
    }

    private func takeDown(_ display: SavedDisplay, _ up: OnDisplay) async {
        let store = DisplayStore.shared
        let kept = Set(store.records(for: display.id).map(\.remoteID))
        let previous = up.previous.flatMap { kept.contains($0) ? $0 : nil }
        // It never reached the frame (asleep all morning): there's nothing to undo there.
        let reached = display.currentItemID == up.itemID
        onDisplays[display.id] = nil
        save()
        if display.pendingItemID == up.itemID { store.modify(display.id) { $0.pendingItemID = nil } }
        if reached {
            // A sleeping Fraimic keeps this waiting and changes the moment it wakes.
            if let previous {
                await store.show(previous, on: display.id)
            } else {
                await store.showNext(on: display.id)
            }
        }
        try? await store.makeTarget(for: display).remove([up.itemID])
        status[display.id] = nil
    }

    private static func time() -> String {
        Date().formatted(date: .omitted, time: .shortened)
    }
}
