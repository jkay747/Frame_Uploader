import CoreGraphics
import Foundation
import os
import Vision

/// The paid features, gathered on the main window's Pro tab (see `ProFeature`) and unlocked together.
/// `ProStore` keeps `isPurchased` up to date from the App Store.
enum Premium {
    static let purchasedKey = "proPurchased"
    /// The switch in builds from Xcode and TestFlight that unlocks Pro without buying it. Named for Guest
    /// mode, the first paid feature, so a Mac that unlocked it stays unlocked.
    static let testUnlockKey = "premiumGuestModeUnlocked"

    static var isPurchased: Bool { UserDefaults.standard.bool(forKey: purchasedKey) }

    static var hasTestUnlock: Bool { UserDefaults.standard.bool(forKey: testUnlockKey) }

    static var isUnlocked: Bool { isPurchased || hasTestUnlock }

    /// Omnipotent Mode, once called God Mode, used to have its own switch. Whoever turned it on has Pro now.
    /// Call once at launch.
    static func migrateOldUnlocks() {
        let oldGodModeKey = "premiumGodModeUnlocked"
        guard UserDefaults.standard.bool(forKey: oldGodModeKey) else { return }
        UserDefaults.standard.set(true, forKey: testUnlockKey)
        UserDefaults.standard.removeObject(forKey: oldGodModeKey)
    }
}

/// What the TVs (and frames following them) show.
enum FrameMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// The connected albums, as scheduled.
    case home
    /// A showcase of scenery with no faces (Pro).
    case guest
    /// Only the photos picked for a party or event.
    case party

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return String(localized: "Home")
        case .guest: return String(localized: "Guest")
        case .party: return String(localized: "Party")
        }
    }

    var systemImage: String {
        switch self {
        case .home: return "house"
        case .guest: return "person.2.slash"
        case .party: return "party.popper"
        }
    }
}

/// One photo picked for Party mode: an Apple Photos photo, or a copy kept in
/// ~/Library/Application Support/FrameUploader/Party/ so it stays readable after the original moves.
struct PartyPhoto: Codable, Hashable, Identifiable, Sendable {
    enum Source: Codable, Hashable, Sendable {
        case library(String)
        case file(String)
    }

    var id = UUID()
    var source: Source
    var name: String

    static let directory: URL = {
        let url = AppSupport.directory.appendingPathComponent("Party", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    var key: String {
        switch source {
        case .library(let identifier): return "apple:" + identifier
        case .file(let fileName): return "party:" + fileName
        }
    }
}

/// A kind of scenery a guest showcase can be built around.
enum GuestTheme: String, Codable, CaseIterable, Identifiable, Sendable {
    case mountains
    case beach
    case metropolitan
    case forest
    case lakes
    case desert
    case winter
    case sunsets
    case gardens
    case architecture

    var id: String { rawValue }

    var title: String {
        switch self {
        case .mountains: return String(localized: "Mountains")
        case .beach: return String(localized: "Beach & Coast")
        case .metropolitan: return String(localized: "Metropolitan")
        case .forest: return String(localized: "Forest & Nature")
        case .lakes: return String(localized: "Lakes & Rivers")
        case .desert: return String(localized: "Desert")
        case .winter: return String(localized: "Winter & Snow")
        case .sunsets: return String(localized: "Sunsets")
        case .gardens: return String(localized: "Gardens & Flowers")
        case .architecture: return String(localized: "Architecture")
        }
    }

    var systemImage: String {
        switch self {
        case .mountains: return "mountain.2"
        case .beach: return "beach.umbrella"
        case .metropolitan: return "building.2"
        case .forest: return "tree"
        case .lakes: return "water.waves"
        case .desert: return "sun.max"
        case .winter: return "snowflake"
        case .sunsets: return "sunset"
        case .gardens: return "camera.macro"
        case .architecture: return "building.columns"
        }
    }

    /// What Unsplash is asked for.
    var unsplashQuery: String {
        switch self {
        case .mountains: return "mountain landscape"
        case .beach: return "beach coast ocean"
        case .metropolitan: return "city skyline"
        case .forest: return "forest nature"
        case .lakes: return "lake river"
        case .desert: return "desert dunes"
        case .winter: return "snow winter landscape"
        case .sunsets: return "sunset landscape"
        case .gardens: return "garden flowers"
        case .architecture: return "architecture building"
        }
    }

    /// Words in Vision's scene labels (split at underscores, e.g. "sunset_sunrise") that mean a photo
    /// fits this theme.
    var labelWords: Set<String> {
        switch self {
        case .mountains: return ["mountain", "mountains", "hill", "cliff", "canyon", "volcano", "alpine", "glacier", "valley", "peak"]
        case .beach: return ["beach", "shore", "ocean", "sea", "coast", "seashore", "wave", "waves", "tropical", "island", "lagoon", "reef"]
        case .metropolitan: return ["city", "cityscape", "skyscraper", "skyline", "downtown", "urban", "metropolis", "bridge", "harbor"]
        case .forest: return ["forest", "tree", "trees", "woodland", "jungle", "rainforest", "moss", "fern", "foliage", "meadow", "grassland", "field"]
        case .lakes: return ["lake", "river", "waterfall", "pond", "stream", "creek", "fjord"]
        case .desert: return ["desert", "dune", "dunes", "cactus", "mesa", "badlands", "canyon"]
        case .winter: return ["snow", "snowy", "ice", "frost", "winter", "glacier", "iceberg", "blizzard"]
        case .sunsets: return ["sunset", "sunrise", "dusk", "twilight", "dawn"]
        case .gardens: return ["flower", "flowers", "garden", "blossom", "bloom", "tulip", "rose", "sunflower", "orchid", "lavender"]
        case .architecture: return ["architecture", "building", "castle", "church", "cathedral", "tower", "temple", "monument", "palace", "mosque", "facade"]
        }
    }

    /// How strongly a photo's labels say it fits, 0 when they don't.
    func score(_ analysis: ImageAnalysis) -> Float {
        let wanted = labelWords
        var best: Float = 0
        for (label, confidence) in analysis.labels where confidence >= 0.3 && confidence > best {
            let words = label.lowercased().split(separator: "_").map(String.init)
            if words.contains(where: { wanted.contains($0) }) { best = confidence }
        }
        return best
    }
}

/// How the guest showcase is put together.
struct GuestSettings: Codable, Equatable, Sendable {
    var themes: Set<GuestTheme> = [.mountains, .beach, .forest]
    var includeMyPhotos = true
    var includeUnsplash = true
    /// How many pictures the showcase holds in all.
    var photoCount = 40
}

/// One picture in the guest showcase.
struct GuestPick: Codable, Hashable, Identifiable, Sendable {
    enum Source: Codable, Hashable, Sendable {
        /// An Apple Photos photo, by PhotoKit local identifier.
        case library(String)
        case unsplash(ArtWork)
    }

    var source: Source
    var theme: GuestTheme

    var id: String {
        switch source {
        case .library(let identifier): return "apple:" + identifier
        case .unsplash(let work): return work.id
        }
    }

    var credit: String? {
        if case .unsplash(let work) = source { return work.creditLine }
        return nil
    }
}

/// Home, Guest (a paid feature) and Party modes. Guest and Party both put one hidden "showcase"
/// album on each TV in place of the connected albums, so switching between them swaps the photos.
///
/// Guest mode:
///
/// In Guest mode every TV here, and every frame that follows a TV's schedule, shows a showcase
/// instead of the connected albums: photos with no faces in them, picked from the user's own library
/// (through the Smart Folders index) and from Unsplash, around the themes chosen. Switching back to
/// Home mode takes the showcase off and puts the albums back. Photos uploaded by hand aren't touched.
///
/// The showcase is chosen once and saved in guest-mode.json, so refreshes don't swap the pictures;
/// "Pick New Photos" chooses again.
///
/// Every location has its own (see `Guests`).
@MainActor
final class GuestMode: ObservableObject {
    let locationID: UUID
    private let host: HostWelcome

    static let unsplashKeyDefaultsKey = "unsplashAccessKey"

    @Published private(set) var mode: FrameMode = .home {
        didSet { if mode != oldValue { Guests.shared.modeChanged() } }
    }
    /// Guest or Party: the showcase is up instead of the albums.
    var isOn: Bool { mode != .home }
    @Published private(set) var partyPhotos: [PartyPhoto] = []
    @Published private(set) var isAddingPartyPhotos = false
    @Published var settings = GuestSettings() {
        didSet { if settings != oldValue { save() } }
    }
    @Published private(set) var showcase: [GuestPick] = []
    @Published private(set) var isBuilding = false
    @Published private(set) var lastBuildNote: String?

    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "guest")

    private struct Saved: Codable {
        var isOn: Bool
        var settings: GuestSettings
        var showcase: [GuestPick]
        var note: String?
        var mode: FrameMode?
        var party: [PartyPhoto]?

        /// Saves from before Party mode only have isOn.
        var resolvedMode: FrameMode {
            let saved = mode ?? (isOn ? .guest : .home)
            // Guest and Party are both Pro features.
            return saved != .home && !Premium.isUnlocked ? .home : saved
        }
    }

    init(locationID: UUID, host: HostWelcome) {
        self.locationID = locationID
        self.host = host
        guard let data = try? Data(contentsOf: LocationFiles.url(LocationFiles.guestMode, at: locationID)),
              let saved = try? JSONDecoder().decode(Saved.self, from: data)
        else { return }
        mode = saved.resolvedMode
        partyPhotos = saved.party ?? []
        settings = saved.settings
        showcase = saved.showcase
        lastBuildNote = saved.note
    }

    private func save() {
        let saved = Saved(isOn: mode == .guest, settings: settings, showcase: showcase, note: lastBuildNote, mode: mode, party: partyPhotos)
        guard let data = try? JSONEncoder().encode(saved) else { return }
        LocationFiles.write(data, LocationFiles.guestMode, at: locationID)
    }

    var unsplashKey: String {
        (UserDefaults.standard.string(forKey: Self.unsplashKeyDefaultsKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Switches mode. Guest picks a showcase first if there isn't one; Party needs photos picked.
    /// Returns a reason if the mode couldn't change. The caller refreshes the TVs.
    @discardableResult
    func setMode(_ new: FrameMode) async -> String? {
        switch new {
        case .home:
            break
        case .guest:
            guard Premium.isUnlocked else { return String(localized: "Guest mode is part of PixtureFrame Pro. Unlock it on the Pro tab.") }
            if showcase.isEmpty { await rebuild() }
            guard !showcase.isEmpty else {
                return lastBuildNote ?? String(localized: "No pictures fit yet, so Guest mode stayed off.")
            }
        case .party:
            guard Premium.isUnlocked else { return String(localized: "Party mode is part of PixtureFrame Pro. Unlock it on the Pro tab.") }
            guard !partyPhotos.isEmpty else { return String(localized: "Pick some party photos first.") }
        }
        // Guests arriving: Host mode's title card goes up for them.
        if mode == .home, new != .home { host.newStay() }
        mode = new
        save()
        return nil
    }

    // MARK: - Party photos

    /// Adds photos to the party set: Apple Photos photos by reference, anything else copied in.
    /// Returns how many couldn't be read.
    @discardableResult
    func addPartyPhotos(_ items: [PhotoItem]) async -> Int {
        isAddingPartyPhotos = true
        defer { isAddingPartyPhotos = false }
        var known = Set(partyPhotos.map(\.key))
        var added: [PartyPhoto] = []
        var failed = 0
        for item in items {
            if case .library(let identifier) = item.origin {
                let photo = PartyPhoto(source: .library(identifier), name: item.name)
                if known.insert(photo.key).inserted { added.append(photo) }
                continue
            }
            do {
                let data = try await PhotoLoader.data(for: item.origin)
                let fileName = UUID().uuidString + "." + Self.fileExtension(for: item.origin)
                try data.write(to: PartyPhoto.directory.appendingPathComponent(fileName), options: .atomic)
                added.append(PartyPhoto(source: .file(fileName), name: item.name))
            } catch {
                failed += 1
            }
        }
        partyPhotos.append(contentsOf: added)
        save()
        return failed
    }

    private static func fileExtension(for origin: PhotoOrigin) -> String {
        if case .file(let url) = origin, !url.pathExtension.isEmpty { return url.pathExtension.lowercased() }
        return "jpg"
    }

    func removePartyPhoto(_ id: PartyPhoto.ID) {
        guard let index = partyPhotos.firstIndex(where: { $0.id == id }) else { return }
        let photo = partyPhotos.remove(at: index)
        Guests.shared.deleteFile(of: photo)
        save()
    }

    func clearPartyPhotos() {
        let removed = partyPhotos
        partyPhotos = []
        for photo in removed { Guests.shared.deleteFile(of: photo) }
        save()
    }

    nonisolated static func partyURL(_ fileName: String) -> URL {
        PartyPhoto.directory.appendingPathComponent(fileName)
    }

    // MARK: - Choosing the showcase

    /// Chooses the showcase again from the themes and sources in `settings`.
    func rebuild() async {
        guard !isBuilding else { return }
        isBuilding = true
        defer { isBuilding = false }

        let settings = self.settings
        let themes = GuestTheme.allCases.filter { settings.themes.contains($0) }
        guard !themes.isEmpty else {
            lastBuildNote = String(localized: "Pick at least one theme.")
            save()
            return
        }
        let total = max(settings.photoCount, themes.count)
        // Half from the library and half from Unsplash when both are on; the library's shortfall is
        // made up from Unsplash and the other way round.
        let wantsBoth = settings.includeMyPhotos && settings.includeUnsplash
        let libraryTarget = settings.includeMyPhotos ? (wantsBoth ? total / 2 : total) : 0

        var notes: [String] = []
        var library: [GuestPick] = []
        if settings.includeMyPhotos {
            library = await pickFromLibrary(themes: themes, count: libraryTarget)
            if LibraryIndex.shared.count == 0 {
                notes.append(String(localized: "Your Photos library isn't indexed yet, so none of your photos could be checked. Index it below."))
            } else {
                notes.append(String(localized: "\(library.count) of your photos fit, with no faces in them."))
            }
        }

        var unsplash: [GuestPick] = []
        if settings.includeUnsplash {
            if unsplashKey.isEmpty {
                notes.append(String(localized: "Add an Unsplash access key to mix in Unsplash photos."))
            } else {
                do {
                    unsplash = try await pickFromUnsplash(themes: themes, count: total - library.count)
                    notes.append(String(localized: "\(unsplash.count) Unsplash photos, checked for faces."))
                } catch {
                    notes.append(String(localized: "Unsplash: \(error.localizedDescription)"))
                }
            }
        }

        // Interleave so themes and sources alternate on screen.
        var mixed: [GuestPick] = []
        let longest = max(library.count, unsplash.count)
        for index in 0..<longest {
            if index < library.count { mixed.append(library[index]) }
            if index < unsplash.count { mixed.append(unsplash[index]) }
        }
        showcase = Array(mixed.prefix(total))
        lastBuildNote = notes.joined(separator: " ")
        log.info("Guest showcase: \(self.showcase.count) pictures")
        save()
    }

    private func pickFromLibrary(themes: [GuestTheme], count: Int) async -> [GuestPick] {
        guard count > 0 else { return [] }
        let index = LibraryIndex.shared
        await index.load()
        var byTheme: [GuestTheme: [(id: String, score: Float)]] = [:]
        for photo in index.photos.values {
            let analysis = photo.analysis
            // Guests see scenery, not the family: no faces, no people, no documents, nothing dull.
            guard analysis.faces == 0, !analysis.hasPeople, !analysis.isDocument else { continue }
            if let quality = analysis.quality, quality.isUtility || quality.bodies > 0 { continue }
            guard photo.isLandscape else { continue }
            var best: (GuestTheme, Float)?
            for theme in themes {
                let score = theme.score(analysis)
                if score > 0, score > (best?.1 ?? 0) { best = (theme, score) }
            }
            if let best { byTheme[best.0, default: []].append((photo.id, best.1)) }
        }
        // The strongest matches of each theme, a few more than needed, then shuffled for variety.
        let perTheme = max(1, Int((Double(count) / Double(themes.count)).rounded(.up)))
        var lists: [[GuestPick]] = themes.map { theme in
            let ranked = (byTheme[theme] ?? []).sorted { $0.score > $1.score }.prefix(perTheme * 3).shuffled()
            return ranked.prefix(perTheme).map { GuestPick(source: .library($0.id), theme: theme) }
        }
        return Self.roundRobin(&lists, limit: count)
    }

    private func pickFromUnsplash(themes: [GuestTheme], count: Int) async throws -> [GuestPick] {
        guard count > 0 else { return [] }
        let perTheme = max(1, Int((Double(count) / Double(themes.count)).rounded(.up)))
        var lists: [[GuestPick]] = []
        var lastError: Error?
        for theme in themes {
            do {
                let found = try await UnsplashClient.search(theme.unsplashQuery, key: unsplashKey, perPage: min(30, perTheme * 2))
                var kept: [GuestPick] = []
                for photo in found where kept.count < perTheme {
                    // Unsplash has no "no people" filter, so look at each one.
                    guard await UnsplashClient.hasNoPeople(photo.work) else { continue }
                    kept.append(GuestPick(source: .unsplash(photo.work), theme: theme))
                    // Unsplash asks apps to report each photo they use.
                    await UnsplashClient.reportUse(photo.downloadLocation, key: unsplashKey)
                }
                lists.append(kept)
            } catch {
                lastError = error
                lists.append([])
            }
        }
        let picks = Self.roundRobin(&lists, limit: count)
        if picks.isEmpty, let lastError { throw lastError }
        return picks
    }

    private static func roundRobin(_ lists: inout [[GuestPick]], limit: Int) -> [GuestPick] {
        var result: [GuestPick] = []
        var index = 0
        while result.count < limit, lists.contains(where: { !$0.isEmpty }) {
            let slot = index % lists.count
            if !lists[slot].isEmpty { result.append(lists[slot].removeFirst()) }
            index += 1
        }
        return result
    }

    /// What a TV's location has for it right now.
    private struct Content: Sendable {
        var mode: FrameMode
        var party: [PartyPhoto]
        var showcase: [GuestPick]
        /// The message chosen for this TV.
        var message: HostMessage
        var messageKey: String
        var scanCard: URL?
    }

    private static func content(for tvID: UUID?) -> Content {
        let store = TVStore.shared
        let tv = store.tv(tvID) ?? store.activeTV
        let place = Guests.shared.at(tv)
        let message = place.host.message(for: tv)
        return Content(
            mode: Premium.isUnlocked ? place.guest.mode : .home,
            party: place.guest.partyPhotos,
            showcase: place.guest.showcase,
            message: message,
            messageKey: "\(place.id.uuidString)-\(message.id.uuidString)",
            scanCard: place.uploads.cardIfShown()
        )
    }

    /// The showcase as photos for a TV and the frames that follow it: its location's party photos in Party
    /// mode, otherwise its location's Guest showcase.
    nonisolated static func photoItems(for tvID: UUID?, sourceID: UUID) async -> [PhotoItem] {
        let content = await content(for: tvID)
        // A vacation-rental host's welcome and info cards go in with the photos.
        let hostCards = HostWelcome.photoItems(content.message.info, key: content.messageKey, for: content.mode, sourceID: sourceID)
        if content.mode == .party {
            return hostCards + (await partyItems(content.party, scanCard: content.scanCard, sourceID: sourceID))
        }
        let picks = content.showcase
        let libraryIDs = picks.compactMap { pick -> String? in
            if case .library(let identifier) = pick.source { return identifier }
            return nil
        }
        let names = await Task.detached(priority: .userInitiated) {
            Dictionary(PhotoLibrary.assets(withIDs: libraryIDs).map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        }.value
        return hostCards + picks.compactMap { pick in
            switch pick.source {
            case .library(let identifier):
                // Deleted from Photos since it was picked.
                guard let name = names[identifier] else { return nil }
                return PhotoItem(origin: .library(identifier), name: name, group: String(localized: "Guest showcase"), sourceID: sourceID)
            case .unsplash(let work):
                return work.photoItem(sourceID: sourceID, group: String(localized: "Guest showcase"))
            }
        }
    }

    nonisolated private static func partyItems(_ photos: [PartyPhoto], scanCard: URL?, sourceID: UUID) async -> [PhotoItem] {
        let libraryIDs = photos.compactMap { photo -> String? in
            if case .library(let identifier) = photo.source { return identifier }
            return nil
        }
        let present = await Task.detached(priority: .userInitiated) {
            Set(PhotoLibrary.assets(withIDs: libraryIDs).map(\.id))
        }.value
        // With guest uploads on, the "Scan to add your photos" card shows in the slideshow too.
        let card = scanCard.map {
            PhotoItem(origin: .file($0), name: String(localized: "Scan to add your photos"), group: String(localized: "Party"), sourceID: sourceID)
        }
        return (card.map { [$0] } ?? []) + photos.compactMap { photo in
            switch photo.source {
            case .library(let identifier):
                guard present.contains(identifier) else { return nil }
                return PhotoItem(origin: .library(identifier), name: photo.name, group: String(localized: "Party"), sourceID: sourceID)
            case .file(let fileName):
                let url = partyURL(fileName)
                guard FileManager.default.fileExists(atPath: url.path) else { return nil }
                return PhotoItem(origin: .file(url), name: photo.name, group: String(localized: "Party"), sourceID: sourceID)
            }
        }
    }
}

// MARK: - Unsplash

/// Searches Unsplash (api.unsplash.com) with the user's own access key. Photos are free to use under
/// the Unsplash License; the app credits the photographer in the Guest Mode window and reports each
/// photo it uses, as Unsplash's API guidelines ask. A new ("demo") key allows 50 requests an hour.
enum UnsplashClient {
    struct Found: Sendable {
        var work: ArtWork
        var downloadLocation: String?
    }

    enum Failure: LocalizedError {
        case badKey
        case rateLimited
        case status(Int)
        case unreadable

        var errorDescription: String? {
            switch self {
            case .badKey: return String(localized: "Unsplash didn't accept the access key. Check it in the Guest Mode window.")
            case .rateLimited: return String(localized: "Unsplash's hourly limit was reached. Try again in an hour.")
            case .status(let code): return String(localized: "Unsplash answered with error \(code).")
            case .unreadable: return String(localized: "Unsplash sent an answer the app couldn't read.")
            }
        }
    }

    private static let utm = "utm_source=frame_uploader&utm_medium=referral"

    private static func request(_ url: URL, key: String) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("Client-ID \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("v1", forHTTPHeaderField: "Accept-Version")
        return request
    }

    static func search(_ query: String, key: String, perPage: Int) async throws -> [Found] {
        var components = URLComponents(string: "https://api.unsplash.com/search/photos")!
        components.queryItems = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "orientation", value: "landscape"),
            URLQueryItem(name: "content_filter", value: "high"),
            URLQueryItem(name: "per_page", value: String(max(1, min(perPage, 30)))),
            // A different page each time, so "Pick New Photos" brings new ones.
            URLQueryItem(name: "page", value: String(Int.random(in: 1...5))),
        ]
        let (data, response) = try await URLSession.shared.data(for: request(components.url!, key: key))
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            switch http.statusCode {
            case 401: throw Failure.badKey
            case 403, 429: throw Failure.rateLimited
            default: throw Failure.status(http.statusCode)
            }
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]]
        else {
            throw Failure.unreadable
        }
        return results.compactMap(found(from:))
    }

    private static func found(from json: [String: Any]) -> Found? {
        guard let id = json["id"] as? String,
              let urls = json["urls"] as? [String: Any],
              let raw = urls["raw"] as? String
        else {
            return nil
        }
        let links = json["links"] as? [String: Any]
        let user = json["user"] as? [String: Any]
        let name = (user?["name"] as? String) ?? "Unknown"
        let about = (json["alt_description"] as? String) ?? (json["description"] as? String) ?? "Unsplash photo"
        let page = (links?["html"] as? String).map { $0 + "?" + utm }
        let separator = raw.contains("?") ? "&" : "?"
        let work = ArtWork(
            id: "unsplash:" + id,
            provider: .unsplash,
            title: about.prefix(1).uppercased() + about.dropFirst(),
            artist: name,
            rights: "Unsplash License",
            pageURL: page,
            // Sized for a 4K screen rather than the camera original.
            imageURLs: [raw + separator + "w=3840&q=85&fm=jpg&fit=max", (urls["full"] as? String) ?? raw],
            previewURL: urls["regular"] as? String,
            thumbnailURL: urls["small"] as? String
        )
        var credited = work
        credited.creditLine = "Photo by \(name) on Unsplash"
        return Found(work: credited, downloadLocation: links?["download_location"] as? String)
    }

    /// Tells Unsplash a photo was used. Failures don't matter to the user.
    static func reportUse(_ location: String?, key: String) async {
        guard let location, let url = URL(string: location) else { return }
        _ = try? await URLSession.shared.data(for: request(url, key: key))
    }

    /// Looks at a small copy for faces and people.
    static func hasNoPeople(_ work: ArtWork) async -> Bool {
        let addresses = [work.thumbnailURL, work.previewURL].compactMap { $0 }
        guard let data = try? await ArtCatalog.downloadImage(from: addresses) else { return false }
        return await Task.detached(priority: .utility) { () -> Bool in
            guard let image = try? ImageLoader.image(from: data, maxPixelSize: 600) else { return false }
            return GuestFaceCheck.hasNoPeople(image)
        }.value
    }
}

enum GuestFaceCheck {
    /// No face and no person Vision can find.
    static func hasNoPeople(_ image: CGImage) -> Bool {
        let faces = VNDetectFaceRectanglesRequest()
        let humans = VNDetectHumanRectanglesRequest()
        humans.upperBodyOnly = false
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([faces, humans])) != nil else { return false }
        return (faces.results ?? []).isEmpty && (humans.results ?? []).filter { $0.confidence > 0.5 }.isEmpty
    }
}
