import Foundation

/// An album the app stays connected to, so it can be refreshed on the TV later.
struct PhotoSource: Codable, Identifiable, Hashable {
    enum Kind: Codable, Hashable {
        /// An Apple Photos album (often an iCloud shared album), by PhotoKit local identifier.
        case appleAlbum(id: String)
        /// A Google Photos album with link sharing turned on.
        case googleAlbum(link: String)
        /// A local album of public-domain works (see `ArtAlbumStore`).
        case artAlbum(id: UUID)
        /// Photos a Smart Folder found in Apple Photos (see `SmartFolderStore`).
        case smartFolder(id: UUID)
        /// Guest mode's showcase for one TV (see `GuestMode`). Hidden from the connected albums list.
        case guestShowcase
        /// Pictures sent to this Mac, a hub, from another one (see `HubLibrary`). One per TV.
        case sentRemotely
    }

    static let sentRemotelyTitle = String(localized: "Sent from my other Mac")

    var id = UUID()
    var kind: Kind
    var title: String
    /// Included in scheduled refreshes.
    var autoRefresh = true
    var lastRefreshed: Date?
    /// One line about the last refresh, shown in the list.
    var lastResult: String?
    var lastRefreshFailed = false
    var photoCount: Int?
    /// Weekdays (1 = Sunday … 7) this album is on the TV when the day schedule is on. Nil means every day.
    var days: Set<Int>?
    /// Photos the user unticked, by `PhotoOrigin.stableKey`; they're never sent to the TV.
    /// Photos added to the album later aren't in here, so they're sent like any other.
    var excludedKeys: Set<String>?
    /// The TV this album is shown on (see `TVStore`). Saved before several TVs: nil, then set to the first TV on load.
    var tvID: UUID?

    func isScheduled(on weekday: Int) -> Bool {
        days?.contains(weekday) ?? true
    }

    var serviceName: String {
        switch kind {
        case .appleAlbum: return "Apple Photos"
        case .googleAlbum: return "Google Photos"
        case .artAlbum: return String(localized: "Public Domain Art")
        case .smartFolder: return String(localized: "Smart Folder")
        case .guestShowcase: return String(localized: "Guest Mode")
        case .sentRemotely: return String(localized: "Hub")
        }
    }

    var systemImage: String {
        switch kind {
        case .appleAlbum: return "photo.on.rectangle.angled"
        case .googleAlbum: return "link"
        case .artAlbum: return "building.columns"
        case .smartFolder: return "sparkles.rectangle.stack"
        case .guestShowcase: return "person.2.slash"
        case .sentRemotely: return "antenna.radiowaves.left.and.right"
        }
    }
}

enum PhotoSourceError: LocalizedError {
    case appleAlbumMissing
    case photosAccessDenied
    case artAlbumMissing

    var errorDescription: String? {
        switch self {
        case .appleAlbumMissing:
            return String(localized: "This album is no longer in Apple Photos. It may have been deleted, or you left the shared album.")
        case .photosAccessDenied:
            return PhotoLibraryError.accessDenied.localizedDescription
        case .artAlbumMissing:
            return String(localized: "This art album no longer exists.")
        }
    }
}

/// The connected albums, saved in ~/Library/Application Support/FrameUploader/sources.json.
@MainActor
final class SourceStore: ObservableObject {
    static let shared = SourceStore()

    @Published private(set) var sources: [PhotoSource] = []

    private let fileURL = AppSupport.directory.appendingPathComponent("sources.json")

    init() {
        load()
    }

    /// The albums of the TV the window is working with.
    var activeSources: [PhotoSource] { sources(for: TVStore.shared.activeTVID) }
    /// The active TV's albums that refresh on the schedule.
    var autoRefreshSources: [PhotoSource] { activeSources.filter(\.autoRefresh) }

    /// A TV's connected albums (not its Guest showcase).
    func sources(for tvID: UUID) -> [PhotoSource] {
        sources.filter { $0.tvID == tvID && $0.kind != .guestShowcase }
    }

    /// The TV's Guest showcase, made the first time it's needed. It never refreshes on its own:
    /// the scheduler puts it up in Guest mode and takes it off in Home mode.
    func guestSource(for tvID: UUID) -> PhotoSource {
        if let existing = existingGuestSource(for: tvID) { return existing }
        var source = PhotoSource(kind: .guestShowcase, title: String(localized: "Guest showcase"))
        source.tvID = tvID
        source.autoRefresh = false
        sources.append(source)
        save()
        return source
    }

    func existingGuestSource(for tvID: UUID) -> PhotoSource? {
        sources.first { $0.tvID == tvID && $0.kind == .guestShowcase }
    }

    func autoRefreshSources(for tvID: UUID) -> [PhotoSource] {
        sources(for: tvID).filter(\.autoRefresh)
    }

    /// When a TV is removed, its albums go too.
    func removeAll(forTV tvID: UUID) {
        sources.removeAll { $0.tvID == tvID }
        save()
    }

    func source(_ id: UUID) -> PhotoSource? {
        sources.first { $0.id == id }
    }

    /// Adds the album unless it's already connected; returns the connected source either way.
    /// `excludedKeys`, when given, replaces the photos left out of its uploads. The same album can be
    /// connected to several TVs, each with its own choices; `tvID` defaults to the active TV.
    @discardableResult
    func connect(_ kind: PhotoSource.Kind, title: String, excludedKeys: Set<String>? = nil, tvID: UUID? = nil) -> PhotoSource {
        let tvID = tvID ?? TVStore.shared.activeTVID
        if let existing = sources.first(where: { $0.kind == kind && $0.tvID == tvID }) {
            if let excludedKeys { setExcludedKeys(excludedKeys, for: existing.id) }
            return self.source(existing.id) ?? existing
        }
        var source = PhotoSource(kind: kind, title: title)
        source.tvID = tvID
        if let excludedKeys, !excludedKeys.isEmpty { source.excludedKeys = excludedKeys }
        sources.append(source)
        save()
        return source
    }

    func setAutoRefresh(_ enabled: Bool, for id: UUID) {
        update(id) { $0.autoRefresh = enabled }
    }

    func setExcludedKeys(_ keys: Set<String>, for id: UUID) {
        update(id) { $0.excludedKeys = keys.isEmpty ? nil : keys }
    }

    func setDays(_ days: Set<Int>, for id: UUID) {
        update(id) { $0.days = days == DaySchedule.allDays ? nil : days }
    }

    func recordRefresh(_ id: UUID, title: String?, photoCount: Int?, result: String, failed: Bool) {
        update(id) { source in
            if let title, !title.isEmpty { source.title = title }
            if let photoCount { source.photoCount = photoCount }
            source.lastRefreshed = Date()
            source.lastResult = result
            source.lastRefreshFailed = failed
        }
    }

    func remove(_ id: UUID) {
        sources.removeAll { $0.id == id }
        save()
    }

    private func update(_ id: UUID, _ change: (inout PhotoSource) -> Void) {
        guard let index = sources.firstIndex(where: { $0.id == id }) else { return }
        change(&sources[index])
        save()
    }

    // MARK: - Reading an album's current photos

    struct Snapshot {
        var title: String
        var items: [PhotoItem]
    }

    /// The album's photos as they are right now.
    nonisolated static func currentPhotos(of source: PhotoSource) async throws -> Snapshot {
        switch source.kind {
        case .appleAlbum(let albumID):
            guard await PhotoLibrary.requestAccess() else { throw PhotoSourceError.photosAccessDenied }
            return try await Task.detached(priority: .userInitiated) {
                guard let album = PhotoLibrary.album(withID: albumID) else { throw PhotoSourceError.appleAlbumMissing }
                let items = PhotoLibrary.assets(inAlbum: albumID).map {
                    PhotoItem(origin: .library($0.id), name: $0.name, group: album.title, sourceID: source.id)
                }
                return Snapshot(title: album.title, items: items)
            }.value

        case .googleAlbum(let link):
            guard let url = GooglePhotosAlbum.normalizedLink(link) else { throw GooglePhotosError.notAGoogleLink }
            let contents = try await GooglePhotosAlbum.fetch(link: url)
            let items = contents.photos.enumerated().map { index, photo in
                PhotoItem(
                    origin: .remote(photo),
                    name: "\(contents.title) \(index + 1)",
                    group: contents.title,
                    sourceID: source.id
                )
            }
            return Snapshot(title: contents.title, items: items)

        case .artAlbum(let albumID):
            guard let album = ArtAlbumStore.readAlbum(albumID) else { throw PhotoSourceError.artAlbumMissing }
            let items = album.works.map { $0.photoItem(sourceID: source.id, group: album.name) }
            return Snapshot(title: album.name, items: items)

        case .guestShowcase:
            return Snapshot(title: String(localized: "Guest showcase"), items: await GuestMode.photoItems(for: source.tvID, sourceID: source.id))

        case .sentRemotely:
            let items = try HubLibrary.photoItems(tvID: source.tvID, sourceID: source.id, group: source.title)
            return Snapshot(title: source.title, items: items)

        case .smartFolder(let folderID):
            guard await PhotoLibrary.requestAccess() else { throw PhotoSourceError.photosAccessDenied }
            let (title, photoIDs) = try await SmartFolderEngine.photosForTV(folderID)
            let items = await Task.detached(priority: .userInitiated) {
                PhotoLibrary.assets(withIDs: photoIDs).map {
                    PhotoItem(origin: .library($0.id), name: $0.name, group: title, sourceID: source.id)
                }
            }.value
            return Snapshot(title: title, items: items)
        }
    }

    // MARK: - Saving

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        sources = (try? decoder.decode([PhotoSource].self, from: data)) ?? []
        // Albums connected before several TVs belong to the TV that was set up then.
        if sources.contains(where: { $0.tvID == nil }) {
            let first = TVStore.shared.tvs[0].id
            for index in sources.indices where sources[index].tvID == nil {
                sources[index].tvID = first
            }
            save()
        }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(sources) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

// MARK: - Schedule

/// How often connected albums are refreshed, as chosen in the Connected Albums window.
enum RefreshFrequency: String, CaseIterable, Identifiable {
    case minutes, hourly, every6Hours, daily, weekly

    var id: String { rawValue }

    var label: String {
        switch self {
        case .minutes: return String(localized: "Every … minutes")
        case .hourly: return String(localized: "Every hour")
        case .every6Hours: return String(localized: "Every 6 hours")
        case .daily: return String(localized: "Every day")
        case .weekly: return String(localized: "Every week")
        }
    }

    var usesTimeOfDay: Bool { self == .daily || self == .weekly }
}

struct RefreshSchedule: Equatable {
    var frequency: RefreshFrequency
    /// Minutes after midnight, for daily and weekly refreshes.
    var minuteOfDay: Int
    /// 1 = Sunday … 7 = Saturday, as Calendar counts them, for weekly refreshes.
    var weekday: Int
    /// For the "every few minutes" schedule.
    var intervalMinutes: Int = AppSettings.defaultRefreshIntervalMinutes

    static let intervalRange = 1...120
    /// Offered in the menu; any other whole number in `intervalRange` can be typed in.
    static let intervalPresets = [1, 2, 5, 10, 15, 20, 30, 45, 60, 90, 120]

    static func clampedInterval(_ minutes: Int) -> Int {
        min(max(minutes, intervalRange.lowerBound), intervalRange.upperBound)
    }

    /// A TV's refresh schedule, from its settings store.
    static func current(_ defaults: UserDefaults) -> RefreshSchedule {
        RefreshSchedule(
            frequency: RefreshFrequency(rawValue: defaults.string(forKey: SettingsKey.refreshFrequency) ?? "") ?? .daily,
            minuteOfDay: defaults.integer(forKey: SettingsKey.refreshMinuteOfDay),
            weekday: min(max(defaults.integer(forKey: SettingsKey.refreshWeekday), 1), 7),
            intervalMinutes: clampedInterval(defaults.integer(forKey: SettingsKey.refreshIntervalMinutes))
        )
    }

    /// The first scheduled time after `date`.
    func nextRun(after date: Date, calendar: Calendar = .current) -> Date {
        switch frequency {
        case .minutes:
            return date.addingTimeInterval(TimeInterval(intervalMinutes * 60))
        case .hourly:
            return date.addingTimeInterval(3600)
        case .every6Hours:
            return date.addingTimeInterval(6 * 3600)
        case .daily, .weekly:
            var components = DateComponents()
            components.hour = minuteOfDay / 60
            components.minute = minuteOfDay % 60
            if frequency == .weekly { components.weekday = weekday }
            return calendar.nextDate(after: date, matching: components, matchingPolicy: .nextTime) ?? date.addingTimeInterval(86400)
        }
    }

    var description: String {
        switch frequency {
        case .minutes:
            return IntervalUnit.describeEvery(intervalMinutes)
        case .hourly:
            return IntervalUnit.describeEvery(60)
        case .every6Hours:
            return IntervalUnit.describeEvery(360)
        case .daily:
            return String(localized: "every day at \(Self.timeString(minuteOfDay))")
        case .weekly:
            let day = Calendar.current.weekdaySymbols[weekday - 1]
            return String(localized: "every \(day) at \(Self.timeString(minuteOfDay))")
        }
    }

    static func timeString(_ minuteOfDay: Int) -> String {
        var components = DateComponents()
        components.hour = minuteOfDay / 60
        components.minute = minuteOfDay % 60
        let date = Calendar.current.date(from: components) ?? Date()
        return date.formatted(date: .omitted, time: .shortened)
    }
}
