import Foundation
import Network
import os

/// A place with Frame TVs, such as a home or a holiday house.
struct TVLocation: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
}

/// One Frame TV the app knows. Its address, pairing, mat, slideshow, schedule and other settings
/// live in its own settings store (see `TVSettings`); its connected albums point at it by `id`.
struct FrameTV: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var locationID: UUID

    /// Used until the TV is set up and tells the app its own name.
    static let placeholderName = "Frame TV"

    var defaults: UserDefaults { TVSettings.defaults(for: id) }
    /// What the upload history and pairing are filed under. Addresses repeat between houses, IDs don't.
    var registryKey: String { id.uuidString }
    var host: String { AppSettings.normalizedHost(defaults.string(forKey: SettingsKey.tvHost) ?? "") }
}

/// Photos were meant for a TV at a location that hasn't been bought.
struct LocationLockedError: LocalizedError {
    let location: String

    var errorDescription: String? {
        String(localized: "“\(location)” is an extra location that isn't unlocked yet. Unlock it in TVs & Locations to put photos on its TVs.")
    }
}

/// Each TV's settings, kept in a separate UserDefaults store so the same keys (`SettingsKey`)
/// mean "this TV's" value. Views get the selected TV's store through `.defaultAppStorage`.
enum TVSettings {
    private static let lock = NSLock()
    private static var cache: [UUID: UserDefaults] = [:]

    static func suiteName(for id: UUID) -> String {
        "com.kay2ventures.FrameUploader.tv.\(id.uuidString)"
    }

    static func defaults(for id: UUID) -> UserDefaults {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[id] { return cached }
        let defaults = UserDefaults(suiteName: suiteName(for: id)) ?? .standard
        AppSettings.registerTVDefaults(on: defaults)
        cache[id] = defaults
        return defaults
    }

    /// Deletes a removed TV's settings.
    static func erase(_ id: UUID) {
        lock.lock()
        cache[id] = nil
        lock.unlock()
        UserDefaults.standard.removePersistentDomain(forName: suiteName(for: id))
    }
}

/// The locations and TVs, which TV the window is working with, and where the Mac is right now.
///
/// "Where the Mac is" is worked out by asking each saved TV's last address who's there: a TV that
/// answers with its own device ID or MAC address is on this network, so its location is the current
/// one. This runs at launch, when the Mac's network changes and after it wakes. Scheduled refreshes
/// only run for TVs at the current location, so the app doesn't go looking for the beach house TV
/// from the city flat. The user can also pick the location by hand.
@MainActor
final class TVStore: ObservableObject {
    static let shared = TVStore()

    @Published private(set) var locations: [TVLocation] = []
    @Published private(set) var tvs: [FrameTV] = []
    /// The TV the window, Settings and Connected Albums are working with.
    @Published private(set) var activeTVID: UUID
    /// Where the Mac is now. Nil only before the first network check of a brand-new setup.
    @Published private(set) var currentLocationID: UUID?
    /// TVs that answered at the last network check (or connected since).
    @Published private(set) var reachable: Set<UUID> = []
    @Published private(set) var isCheckingNetwork = false
    @Published private(set) var lastNetworkCheck: Date?
    /// Extra locations bought (see `ProStore`), as last seen on the App Store so they work offline.
    @Published private(set) var extraLocations = UserDefaults.standard.integer(forKey: TVStore.extraLocationsKey)

    /// Locations that work without buying any.
    static let freeLocations = 1
    static let extraLocationsKey = "extraLocationsPurchased"

    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "tvs")
    private let fileURL = AppSupport.directory.appendingPathComponent("tvs.json")
    private var pathMonitor: NWPathMonitor?
    private var pendingCheck: Task<Void, Never>?
    private var runningCheck: Task<Void, Never>?

    private struct Saved: Codable {
        var locations: [TVLocation]
        var tvs: [FrameTV]
        var activeTVID: UUID?
        var currentLocationID: UUID?
    }

    init() {
        activeTVID = UUID()
        if let saved = Self.read(from: fileURL), !saved.locations.isEmpty, !saved.tvs.isEmpty {
            locations = saved.locations
            tvs = saved.tvs
            activeTVID = saved.activeTVID.flatMap { id in saved.tvs.first { $0.id == id }?.id } ?? saved.tvs[0].id
            currentLocationID = saved.currentLocationID
        } else {
            migrateFromSingleTV()
        }
    }

    // MARK: - Looking things up

    var activeTV: FrameTV { tv(activeTVID) ?? tvs[0] }
    var activeDefaults: UserDefaults { activeTV.defaults }
    var hasSeveralTVs: Bool { tvs.count > 1 }

    func tv(_ id: UUID?) -> FrameTV? {
        guard let id else { return nil }
        return tvs.first { $0.id == id }
    }

    /// "Set Up “Living Room Frame” at Home", or "Set Up the New Frame TV at Home" for a TV that hasn't
    /// told the app its own name yet, so it's clear which TV the window is for.
    func setupTitle(for tv: FrameTV) -> String {
        let place = location(tv.locationID)?.name
        if tv.name == FrameTV.placeholderName {
            return place.map { String(localized: "Set Up the New Frame TV at \($0)") } ?? String(localized: "Set Up the New Frame TV")
        }
        return place.map { String(localized: "Set Up “\(tv.name)” at \($0)") } ?? String(localized: "Set Up “\(tv.name)”")
    }

    func location(_ id: UUID?) -> TVLocation? {
        guard let id else { return nil }
        return locations.first { $0.id == id }
    }

    func tvs(in locationID: UUID) -> [FrameTV] {
        tvs.filter { $0.locationID == locationID }
    }

    /// TVs at the location the Mac is at now. Everything, if that isn't known yet.
    var tvsHere: [FrameTV] {
        guard let currentLocationID, location(currentLocationID) != nil else { return tvs }
        return tvs(in: currentLocationID)
    }

    func isHere(_ tv: FrameTV) -> Bool {
        tvsHere.contains { $0.id == tv.id }
    }

    /// The first location is free and each purchase adds one, in the order they were added. A yearly plan covers
    /// as many as it has homes. A locked location can be set up, but its TVs get no photos.
    func isLocked(_ locationID: UUID) -> Bool {
        #if os(macOS)
        // The test unlock in builds from Xcode and TestFlight covers locations too. Buying Pro doesn't.
        guard !Premium.hasTestUnlock else { return false }
        #endif
        guard let index = locations.firstIndex(where: { $0.id == locationID }) else { return false }
        var unlocked = Self.freeLocations + extraLocations
        #if os(macOS)
        unlocked = max(unlocked, CloudAccess.homes)
        #endif
        return index >= unlocked
    }

    func isLocked(_ tv: FrameTV) -> Bool { isLocked(tv.locationID) }

    /// TVs here that PixtureFrame keeps up to date.
    var unlockedTVsHere: [FrameTV] { tvsHere.filter { !isLocked($0) } }

    func setExtraLocations(_ count: Int) {
        guard count != extraLocations else { return }
        extraLocations = count
        UserDefaults.standard.set(count, forKey: Self.extraLocationsKey)
    }

    /// How to name a TV in messages: "your TV" while there's only one.
    func label(for id: UUID?) -> String {
        guard hasSeveralTVs, let tv = tv(id) else { return String(localized: "your TV") }
        return tv.name
    }

    /// Another saved TV that this identity belongs to, if any.
    func savedTV(matching identity: TVIdentity, excluding id: UUID? = nil) -> FrameTV? {
        tvs.first { $0.id != id && (TVLocator.savedIdentity(in: $0.defaults)?.matches(identity) ?? false) }
    }

    // MARK: - Choosing

    func select(_ id: UUID) {
        guard tv(id) != nil, id != activeTVID else { return }
        activeTVID = id
        save()
    }

    /// The user says where they are, or a TV answered that shows it.
    func setCurrentLocation(_ id: UUID) {
        guard location(id) != nil, currentLocationID != id else { return }
        log.info("Now at \(self.location(id)?.name ?? "?", privacy: .public)")
        currentLocationID = id
        // Work with a TV that's here. (Picking a TV elsewhere by hand afterwards is fine; it sticks.)
        if activeTV.locationID != id, let here = tvs(in: id).first(where: { reachable.contains($0.id) }) ?? tvs(in: id).first {
            activeTVID = here.id
        }
        save()
    }

    // MARK: - Editing

    @discardableResult
    func addLocation(named name: String) -> TVLocation {
        let location = TVLocation(name: Self.cleaned(name, or: String(localized: "New Location")))
        locations.append(location)
        save()
        return location
    }

    func renameLocation(_ id: UUID, to name: String) {
        guard let index = locations.firstIndex(where: { $0.id == id }) else { return }
        locations[index].name = Self.cleaned(name, or: locations[index].name)
        save()
    }

    /// Removes a location and its TVs. The last location can't be removed.
    func removeLocation(_ id: UUID) {
        guard locations.count > 1, location(id) != nil else { return }
        let doomed = tvs(in: id)
        guard doomed.count < tvs.count else { return }
        for tv in doomed { removeTV(tv.id) }
        locations.removeAll { $0.id == id }
        if currentLocationID == id { currentLocationID = activeTV.locationID }
        save()
        #if os(macOS)
        Guests.shared.forget(id)
        #endif
    }

    /// Adds a TV, not yet set up. (It isn't selected: switching TVs rebuilds the window.)
    @discardableResult
    func addTV(in locationID: UUID, named name: String = FrameTV.placeholderName) -> FrameTV {
        let tv = FrameTV(name: Self.cleaned(name, or: FrameTV.placeholderName), locationID: locationID)
        tvs.append(tv)
        save()
        return tv
    }

    func renameTV(_ id: UUID, to name: String) {
        guard let index = tvs.firstIndex(where: { $0.id == id }) else { return }
        tvs[index].name = Self.cleaned(name, or: tvs[index].name)
        save()
    }

    func moveTV(_ id: UUID, to locationID: UUID) {
        guard let index = tvs.firstIndex(where: { $0.id == id }), location(locationID) != nil, tvs[index].locationID != locationID else { return }
        tvs[index].locationID = locationID
        save()
        #if os(macOS)
        // The new location has its own guest messages.
        HostTitleCard.shared.forgetDismissal(on: tvs[index])
        #endif
    }

    /// Forgets a TV: its settings, pairing, upload history and connected albums. Photos stay on the TV.
    /// The last TV can't be removed.
    func removeTV(_ id: UUID) {
        guard tvs.count > 1, tv(id) != nil else { return }
        tvs.removeAll { $0.id == id }
        #if os(macOS)
        SourceStore.shared.removeAll(forTV: id)
        TVPhotoIndex.shared.erase(tvID: id)
        #endif
        UploadRegistry.shared.forget(host: id.uuidString)
        TokenStore.remove(forTV: id)
        TVSettings.erase(id)
        reachable.remove(id)
        if activeTVID == id { activeTVID = tvsHere.first?.id ?? tvs[0].id }
        save()
    }

    /// Saves the address the user picked or typed for a TV, then learns which TV it is.
    func setHost(_ host: String, for id: UUID) {
        guard let tv = tv(id) else { return }
        let host = AppSettings.normalizedHost(host)
        tv.defaults.set(host, forKey: SettingsKey.tvHost)
        guard !host.isEmpty else { return }
        Task {
            guard let info = try? await TVDeviceInfo.fetch(host: host, timeout: 4), info.isFrameTV else { return }
            TVLocator.remember(info.identity, at: host, in: tv.defaults)
            found(id, name: info.displayName)
        }
    }

    /// The TV answered: it's here, and a TV still called "Frame TV" takes the name it gives itself.
    func found(_ id: UUID, name: String? = nil) {
        guard let index = tvs.firstIndex(where: { $0.id == id }) else { return }
        reachable.insert(id)
        if tvs[index].name == FrameTV.placeholderName, let name = name.map(Self.friendlyName), !name.isEmpty {
            tvs[index].name = name
            save()
        }
        if currentLocationID != tvs[index].locationID {
            currentLocationID = tvs[index].locationID
            save()
        }
    }

    // MARK: - Where are we?

    /// Starts watching for network changes. Safe to call more than once.
    func startWatchingNetwork() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor [weak self] in self?.networkChanged() }
        }
        monitor.start(queue: DispatchQueue(label: "FrameUploader.network"))
        pathMonitor = monitor
        Task { await checkNetwork() }
    }

    /// Waits for the network to settle (Wi-Fi joins in stages), then checks once.
    func networkChanged() {
        pendingCheck?.cancel()
        pendingCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            await self?.checkNetwork()
        }
    }

    /// Asks each set-up TV whether it's at its saved address, and moves to the location of those that are.
    /// If a check is already running, waits for that one, so callers always see a finished result.
    func checkNetwork() async {
        if let runningCheck {
            await runningCheck.value
            return
        }
        let check = Task { await performNetworkCheck() }
        runningCheck = check
        isCheckingNetwork = true
        await check.value
        runningCheck = nil
        isCheckingNetwork = false
    }

    private func performNetworkCheck() async {
        let candidates: [(id: UUID, host: String, identity: TVIdentity)] = tvs.compactMap { tv in
            let host = tv.host
            guard !host.isEmpty, let identity = TVLocator.savedIdentity(in: tv.defaults) else { return nil }
            return (tv.id, host, identity)
        }
        var answered: Set<UUID> = []
        await withTaskGroup(of: UUID?.self) { group in
            for candidate in candidates {
                group.addTask {
                    guard let info = try? await TVDeviceInfo.fetch(host: candidate.host, timeout: 3) else { return nil }
                    return candidate.identity.matches(info.identity) ? candidate.id : nil
                }
            }
            for await id in group {
                if let id { answered.insert(id) }
            }
        }
        reachable = answered
        lastNetworkCheck = Date()

        let here = Dictionary(grouping: answered.compactMap { tv($0)?.locationID }, by: { $0 })
        if let currentLocationID, here[currentLocationID] != nil {
            // Still here.
        } else if let best = here.max(by: { $0.value.count < $1.value.count })?.key {
            setCurrentLocation(best)
        } else if currentLocationID == nil {
            currentLocationID = activeTV.locationID
            save()
        }
        log.info("Network check: \(answered.count) of \(candidates.count) TV(s) answered")
    }

    // MARK: - Saving

    private func save() {
        let saved = Saved(locations: locations, tvs: tvs, activeTVID: activeTVID, currentLocationID: currentLocationID)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(saved) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private static func read(from url: URL) -> Saved? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Saved.self, from: data)
    }

    private static func cleaned(_ name: String, or fallback: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    /// "[TV] Samsung Frame (55")" → "Samsung Frame (55")".
    private static func friendlyName(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespaces)
        if name.hasPrefix("[TV]") { name = String(name.dropFirst(4)).trimmingCharacters(in: .whitespaces) }
        return name
    }

    // MARK: - Moving over from the one-TV app

    /// Before TVs and locations, the app had one TV whose settings sat directly in UserDefaults,
    /// with its pairing and upload history filed under its IP address. They become "Frame TV" at "Home".
    private func migrateFromSingleTV() {
        let home = TVLocation(name: String(localized: "Home"))
        let tv = FrameTV(name: FrameTV.placeholderName, locationID: home.id)
        locations = [home]
        tvs = [tv]
        activeTVID = tv.id
        currentLocationID = home.id

        let standard = UserDefaults.standard
        let target = tv.defaults
        for key in SettingsKey.perTV {
            if let value = standard.object(forKey: key) {
                target.set(value, forKey: key)
            }
        }
        let host = AppSettings.normalizedHost(standard.string(forKey: SettingsKey.tvHost) ?? "")
        if !host.isEmpty {
            if let token = TokenStore.legacyToken(for: host) {
                TokenStore.save(token, forTV: tv.id)
            }
            UploadRegistry.shared.moveHost(from: host, to: tv.registryKey)
            log.info("Moved the TV at \(host, privacy: .public) into Home")
        }
        save()
    }
}
