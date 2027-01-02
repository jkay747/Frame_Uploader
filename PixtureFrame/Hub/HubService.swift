import Foundation
import os

/// Hub mode: this Mac stays at a house and keeps its frames up to date while the owner makes the
/// changes from another Mac (see `RemoteFrames`).
///
/// Everything goes through the PixtureFrame account, and this Mac only makes outgoing connections, so
/// it works behind any router. Every minute it reports what its TVs are doing. Every 30 seconds it reads
/// what the owner wants: which pictures, slideshow and mode each TV should have. (The list of pictures only
/// when it changed, because it can be long.) It works towards that with the app's own album refresh, so a TV
/// that's asleep or off Wi-Fi gets the change when it answers.
///
/// Pairing with the TVs stays in this Mac's Keychain. Removing the hub from the account switches it off here.
@MainActor
final class HubService: ObservableObject {
    static let shared = HubService()

    /// In UserDefaults.standard, so the menu bar item and the app delegate can follow it.
    nonisolated static let onKey = "hubModeOn"

    @Published private(set) var isOn = false
    @Published private(set) var name = ""
    @Published private(set) var hubID: UUID?
    @Published private(set) var isStarting = false
    @Published private(set) var lastContact: Date?
    @Published private(set) var problem: String?

    private weak var coordinator: UploadCoordinator?
    private weak var scheduler: RefreshScheduler?
    private var loops: [Task<Void, Never>] = []
    /// Keeps the Mac from idle sleeping, and macOS from slowing the app down, while it's a hub.
    private var activity: NSObjectProtocol?
    /// The account the hub belongs to.
    private var ownerID: String?
    /// TVs whose pictures changed here but haven't gone up yet.
    private var dirty: Set<UUID> = []
    /// A TV that couldn't be reached isn't tried again until then.
    private var retryAt: [UUID: Date] = [:]
    /// The mode the TVs were last brought in line with.
    private var seenMode: String?
    private var lastNetworkCheck = Date.distantPast
    private var lastPlanCheck = Date()
    /// The pictures each TV should have, as last read from the account.
    private let photoLists = VersionedLists<HubPhoto>()

    private let tvStore = TVStore.shared
    private let sources = SourceStore.shared
    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "hub")
    private let fileURL = AppSupport.directory.appendingPathComponent("hub.json")
    private static let retryDelay: TimeInterval = 5 * 60
    private static let networkCheckInterval: TimeInterval = 5 * 60
    private static let planCheckInterval: TimeInterval = 24 * 60 * 60
    /// While there's no plan, so the hub starts again soon after one is bought.
    private static let missingPlanCheckInterval: TimeInterval = 10 * 60

    private struct Saved: Codable {
        var hubID: UUID
        var name: String
        var ownerID: String?
        var dirty: Set<UUID>
        var seenMode: String?
    }

    init() {
        if let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            hubID = saved.hubID
            name = saved.name
            ownerID = saved.ownerID
            dirty = saved.dirty
            seenMode = saved.seenMode
            isOn = UserDefaults.standard.bool(forKey: Self.onKey)
        }
        if name.isEmpty { name = Self.suggestedName }
    }

    static var suggestedName: String {
        let store = TVStore.shared
        return store.location(store.currentLocationID)?.name ?? String(localized: "Home")
    }

    private func save() {
        guard let hubID else { return }
        let saved = Saved(hubID: hubID, name: name, ownerID: ownerID, dirty: dirty, seenMode: seenMode)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    // MARK: - On and off

    /// Call when the app starts; picks up where it left off if this Mac is a hub.
    func start(coordinator: UploadCoordinator, scheduler: RefreshScheduler) {
        self.coordinator = coordinator
        self.scheduler = scheduler
        if isOn { startLoops() }
    }

    func turnOn(named newName: String) async {
        guard !isOn, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }
        do {
            let (_, userID) = try await PartyCloud.shared.session()
            guard CloudAccess.isActive else { throw PartyCloudError.server(CloudAccess.isNeededMessage) }
            // A hub belongs to one account: signed in to another one, this Mac becomes a new hub.
            if hubID == nil || ownerID != userID { hubID = UUID() }
            ownerID = userID
            name = Self.cleaned(newName)
            guard let hubID else { return }
            let others = try await HubCloud.hubs().filter { $0.id != hubID }
            guard others.count < CloudAccess.homes else {
                throw PartyCloudError.server(String(localized: "Your plan covers \(CloudAccess.homes) homes, and each has a hub already. Remove one, or choose a bigger plan."))
            }
            try await HubCloud.upsert("hubs", conflict: "id", [
                "id": hubID.uuidString, "name": name, "app_version": Self.appVersion, "last_seen": HubCloud.timestamp(),
            ])
            setOn(true)
            problem = nil
            save()
            startLoops()
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Stops following the account. Pictures already on the TVs stay.
    func turnOff() {
        setOn(false)
        loops.forEach { $0.cancel() }
        loops = []
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        problem = nil
    }

    func rename(to newName: String) {
        name = Self.cleaned(newName)
        save()
        if isOn { Task { await report() } }
    }

    private func setOn(_ on: Bool) {
        isOn = on
        UserDefaults.standard.set(on, forKey: Self.onKey)
    }

    private static func cleaned(_ name: String) -> String {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        return trimmed.isEmpty ? suggestedName : trimmed
    }

    private static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    private func startLoops() {
        guard loops.isEmpty else { return }
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Keeping this house's frames up to date")
        // Two loops, so the hub still reports in while it's busy putting pictures on a TV.
        loops = [
            Task { [weak self] in
                while !Task.isCancelled {
                    await self?.report()
                    try? await Task.sleep(for: .seconds(60))
                }
            },
            Task { [weak self] in
                // Let the first report add the frames.
                try? await Task.sleep(for: .seconds(5))
                while !Task.isCancelled {
                    await self?.follow()
                    try? await Task.sleep(for: .seconds(30))
                }
            },
        ]
    }

    /// Whether the cloud is paid for. Looks it up again now and then, since a hub runs for months: a plan is
    /// renewed, bought or ended on another Mac, and nothing tells this one.
    private func hasPlan() async -> Bool {
        let interval = CloudAccess.isActive ? Self.planCheckInterval : Self.missingPlanCheckInterval
        if Date().timeIntervalSince(lastPlanCheck) > interval {
            lastPlanCheck = Date()
            await ProStore.shared.refresh()
            await AccountPurchases.shared.sync()
        }
        guard !CloudAccess.isActive else { return true }
        if isOn { problem = CloudAccess.isNeededMessage }
        return false
    }

    // MARK: - Reporting

    /// Says this hub is running, and what each of its TVs is doing.
    private func report() async {
        guard isOn, let hubID, await hasPlan() else { return }
        if Date().timeIntervalSince(lastNetworkCheck) > Self.networkCheckInterval, coordinator?.isBusy != true {
            lastNetworkCheck = Date()
            await tvStore.checkNetwork()
        }
        do {
            let known = try await HubCloud.update("hubs", where: "id=eq.\(hubID.uuidString)", [
                "name": name,
                "app_version": Self.appVersion,
                "last_seen": HubCloud.timestamp(),
                "mode": Guests.shared.here.guest.mode.rawValue,
            ])
            guard isOn else { return }
            guard known else {
                removedFromAccount()
                return
            }
            for tv in tvStore.unlockedTVsHere where !tv.host.isEmpty {
                try await HubCloud.upsert("hub_frames", conflict: "hub_id,id", [
                    "hub_id": hubID.uuidString,
                    "id": tv.id.uuidString,
                    "name": tv.name,
                    "place": tvStore.location(tv.locationID)?.name ?? "",
                    "status": try HubCloud.json(status(of: tv)),
                    "reported_at": HubCloud.timestamp(),
                ])
            }
            lastContact = Date()
            problem = nil
        } catch {
            log.error("Hub report: \(error.localizedDescription, privacy: .public)")
            if isOn { problem = error.localizedDescription }
        }
    }

    private func status(of tv: FrameTV) -> HubFrameStatus {
        let place = Guests.shared.at(tv)
        return HubFrameStatus(
            online: tvStore.reachable.contains(tv.id),
            pictures: TVPhotoIndex.shared.snapshot(for: tv.id)?.photos.count,
            slideshowEnabled: tv.defaults.bool(forKey: SettingsKey.slideshowEnabled),
            slideshowMinutes: tv.defaults.integer(forKey: SettingsKey.slideshowMinutes),
            slideshowShuffle: tv.defaults.bool(forKey: SettingsKey.slideshowShuffle),
            albums: sources.sources(for: tv.id).filter { $0.kind != .sentRemotely }.map(\.title),
            followers: DisplayStore.shared.followers(of: tv.id).map(\.destinationLabel),
            lastRefresh: scheduler?.lastRunSummaries[tv.id],
            tv: TVLocator.savedIdentity(in: tv.defaults),
            mode: tv.defaults.string(forKey: SettingsKey.appliedGuestMode) ?? FrameMode.home.rawValue,
            message: Self.messageStatus(at: place, on: tv),
            party: Self.partyStatus(at: place)
        )
    }

    private static func messageStatus(at place: LocationGuests, on tv: FrameTV) -> HubMessageStatus? {
        let message = place.host.message(for: tv)
        let info = message.info
        guard info.enabled || info.titleCardEnabled else { return nil }
        return HubMessageStatus(
            name: place.host.allowsMultiple ? place.host.title(of: message) : nil,
            guest: info.activeGuestName(),
            checkout: info.checkoutDate,
            cards: info.enabled ? info.cards().map(\.kind.rawValue) : nil,
            titleCard: HostTitleCard.shared.state(on: tv).rawValue,
            inParty: info.showInParty
        )
    }

    private static func partyStatus(at place: LocationGuests) -> HubPartyStatus? {
        guard place.hasParty else { return nil }
        let hosted = place.cloud.party
        return HubPartyStatus(
            name: hosted?.name ?? place.uploads.displayName,
            photos: place.guest.partyPhotos.count,
            uploads: hosted?.uploadsOpen ?? place.uploads.enabled,
            code: hosted?.code,
            guests: hosted == nil ? place.uploads.guests.count : place.cloud.guests.count,
            guestPhotos: hosted == nil ? place.uploads.guests.reduce(0) { $0 + $1.photos } : place.cloud.photoCount
        )
    }

    private func removedFromAccount() {
        log.info("This hub was removed from the account")
        turnOff()
        problem = String(localized: "This hub was removed from your account, so it's off. The pictures already on the TVs were left alone.")
    }

    // MARK: - Following what the owner wants

    private func follow() async {
        guard isOn, let hubID, CloudAccess.isActive else { return }
        do {
            // Read the hub first: without it (removed, or another account signed in), the lists below would
            // be empty, which must not be taken as "take everything off".
            guard let hub = try await HubCloud.hub(hubID) else {
                if isOn { removedFromAccount() }
                return
            }
            if hub.isPending { try await apply(hub) }
            noticeModeChange()

            for frame in try await HubCloud.frames(of: hubID) {
                guard isOn, !Task.isCancelled else { return }
                guard let tv = tvStore.tv(frame.id) else {
                    // Removed from the app on this Mac.
                    try await HubCloud.removeFrame(frame)
                    continue
                }
                guard tvStore.isHere(tv), !tvStore.isLocked(tv) else { continue }
                if try await syncPictures(of: tv, frame: frame) {
                    dirty.insert(tv.id)
                    retryAt[tv.id] = nil
                    save()
                }
                if frame.isPending {
                    try await apply(frame, to: tv, hubID: hubID)
                } else if dirty.contains(tv.id), canTry(tv) {
                    let trouble = await push(tv)
                    try await HubCloud.update("hub_frames", where: Self.filter(hubID, tv.id), ["problem": HubCloud.orNull(trouble)])
                }
            }
        } catch {
            log.error("Hub sync: \(error.localizedDescription, privacy: .public)")
            if isOn { problem = error.localizedDescription }
        }
    }

    private static func filter(_ hubID: UUID, _ frameID: UUID) -> String {
        "hub_id=eq.\(hubID.uuidString)&id=eq.\(frameID.uuidString)"
    }

    /// Not while something else is using the TV, or soon after it couldn't be reached.
    private func canTry(_ tv: FrameTV) -> Bool {
        guard let coordinator, let scheduler, !coordinator.isBusy, !scheduler.isRefreshing else { return false }
        return Date() >= (retryAt[tv.id] ?? .distantPast)
    }

    /// After a change of mode, from here or from another Mac, every TV is due a refresh until one works.
    /// (The app's own retries stop after a few, and only run with automatic refresh on.)
    private func noticeModeChange() {
        let mode = Guests.shared.here.guest.mode.rawValue
        guard seenMode != mode else { return }
        if seenMode != nil {
            for tv in tvStore.unlockedTVsHere where !tv.host.isEmpty {
                dirty.insert(tv.id)
                retryAt[tv.id] = nil
            }
        }
        seenMode = mode
        save()
    }

    private func apply(_ hub: HubInfo) async throws {
        guard let scheduler, coordinator?.isBusy != true, !scheduler.isRefreshing else { return }
        var trouble: String?
        if let mode = hub.wanted.mode.flatMap(FrameMode.init(rawValue:)), mode != Guests.shared.here.guest.mode {
            let place = Guests.shared.here
            trouble = await place.guest.setMode(mode)
            if trouble == nil { scheduler.guestModeChanged(at: place.id) }
        }
        try await HubCloud.update("hubs", where: "id=eq.\(hub.id.uuidString)", [
            "applied_id": HubCloud.orNull(hub.wantedId?.uuidString),
            "mode": Guests.shared.here.guest.mode.rawValue,
            "problem": HubCloud.orNull(trouble),
        ])
    }

    private func apply(_ frame: HubFrame, to tv: FrameTV, hubID: UUID) async throws {
        guard let coordinator, canTry(tv) else { return }
        let wanted = frame.wanted
        var trouble: String?
        if wanted.changesSlideshow {
            if let enabled = wanted.slideshowEnabled { tv.defaults.set(enabled, forKey: SettingsKey.slideshowEnabled) }
            if let minutes = wanted.slideshowMinutes { tv.defaults.set(min(max(minutes, 1), 10_080), forKey: SettingsKey.slideshowMinutes) }
            if let shuffle = wanted.slideshowShuffle { tv.defaults.set(shuffle, forKey: SettingsKey.slideshowShuffle) }
            trouble = await coordinator.applySlideshow(tvID: tv.id)
            if trouble != nil { retryAt[tv.id] = Date().addingTimeInterval(Self.retryDelay) }
        }
        if trouble == nil, wanted.refreshAlbums == true || dirty.contains(tv.id) {
            trouble = await push(tv)
        }
        var values: [String: Any] = ["problem": HubCloud.orNull(trouble), "status": try HubCloud.json(status(of: tv))]
        // With a problem it stays pending, and is tried again in a few minutes.
        if trouble == nil { values["applied_id"] = HubCloud.orNull(frame.wantedId?.uuidString) }
        try await HubCloud.update("hub_frames", where: Self.filter(hubID, tv.id), values)
    }

    /// Downloads pictures that were sent and deletes ones that were taken back.
    /// Returns whether this Mac's set changed.
    private func syncPictures(of tv: FrameTV, frame: HubFrame) async throws -> Bool {
        let wanted = try await HubCloud.photos(on: frame, in: photoLists)
        let before = HubLibrary.entries(tv.id)
        if wanted.isEmpty, before == nil { return false }

        var entries: [HubLibrary.Entry] = []
        var missing: Error?
        for photo in wanted {
            let url = HubLibrary.fileURL(photo.id, tvID: tv.id)
            if !FileManager.default.fileExists(atPath: url.path) {
                do {
                    let data = try await HubCloud.download(photo.storagePath)
                    try FileManager.default.createDirectory(at: HubLibrary.folder(tv.id), withIntermediateDirectories: true)
                    try data.write(to: url, options: .atomic)
                } catch {
                    // The rest can still go up; this one is tried again next time.
                    missing = error
                    continue
                }
            }
            entries.append(.init(id: photo.id, name: photo.name))
        }
        if let missing { log.error("A sent picture didn't download: \(missing.localizedDescription, privacy: .public)") }
        // Offline halfway through: wait, instead of showing none of them.
        if entries.isEmpty, let missing { throw missing }

        let source = sources.sources(for: tv.id).first { $0.kind == .sentRemotely }
        guard entries != before || source == nil else { return false }
        try HubLibrary.save(entries, tvID: tv.id)
        HubLibrary.deleteFiles(except: Set(entries.map(\.id)), tvID: tv.id)
        if source == nil {
            sources.connect(.sentRemotely, title: PhotoSource.sentRemotelyTitle, tvID: tv.id)
        }
        return true
    }

    /// Refreshes the TV's albums, the sent pictures among them. Returns a problem, if any.
    private func push(_ tv: FrameTV) async -> String? {
        guard let scheduler else { return String(localized: "PixtureFrame is still starting.") }
        let started = Date()
        await scheduler.refreshNow(showSummary: false, tvIDs: [tv.id])

        let onTV = sources.sources.filter { $0.tvID == tv.id }
        let sent = onTV.first { $0.kind == .sentRemotely }
        if let sent, !sent.autoRefresh {
            settle(tv)
            return String(localized: "Auto refresh is off for “\(sent.title)” on the hub, so pictures you send stay off this TV.")
        }
        let showcase = onTV.first { $0.kind == .guestShowcase }
        if sent == nil, showcase == nil, sources.autoRefreshSources(for: tv.id).isEmpty {
            settle(tv)
            return String(localized: "No albums are connected to this TV on the hub yet.")
        }
        // Another album's trouble (a Google link that stopped working, say) isn't a reason to send these again.
        let own = [sent, showcase].compactMap { $0 }
        let checked = (own.isEmpty ? onTV : own).filter { ($0.lastRefreshed ?? .distantPast) >= started }
        if checked.isEmpty {
            retryAt[tv.id] = Date().addingTimeInterval(Self.retryDelay)
            return String(localized: "The refresh didn't run. The hub will try again in a few minutes.")
        }
        if let failed = checked.first(where: \.lastRefreshFailed) {
            retryAt[tv.id] = Date().addingTimeInterval(Self.retryDelay)
            return failed.lastResult ?? String(localized: "The refresh had problems.")
        }
        settle(tv)
        return nil
    }

    /// Nothing more to put on this TV for now.
    private func settle(_ tv: FrameTV) {
        dirty.remove(tv.id)
        retryAt[tv.id] = nil
        save()
    }
}
