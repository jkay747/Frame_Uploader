import Foundation

/// What a Smart Folder looks for, in words the user can read and change.
struct ThemeCard: Codable, Hashable, Sendable {
    enum People: String, Codable, CaseIterable, Identifiable, Sendable {
        case any, none, only
        var id: String { rawValue }
        var label: String {
            switch self {
            case .any: return String(localized: "With or without people")
            case .none: return String(localized: "No people")
            case .only: return String(localized: "Only photos with people")
            }
        }
    }

    enum ColorRule: String, Codable, CaseIterable, Identifiable, Sendable {
        case any, color, blackAndWhite
        var id: String { rawValue }
        var label: String {
            switch self {
            case .any: return String(localized: "Color or black and white")
            case .color: return String(localized: "Color only")
            case .blackAndWhite: return String(localized: "Black and white only")
            }
        }
    }

    /// One line, e.g. "Black-and-white beach landscapes".
    var name: String
    /// 3 to 8 words the photos should be about, e.g. "beach", "sunset".
    var tags: [String]
    /// 0 (loose: more photos, some a stretch) … 1 (strict: fewer, closer matches).
    var strictness: Double = 0.5
    var people: People = .any
    var color: ColorRule = .any
    var landscapeOnly = false
}

/// A photo a Smart Folder found.
struct Suggestion: Codable, Hashable, Identifiable, Sendable {
    enum State: String, Codable, Sendable {
        /// Waiting for the user to look at it.
        case waiting
        /// Goes to the TV.
        case added
        /// The user said no; it's never suggested again.
        case rejected
    }

    /// PhotoKit local identifier.
    var id: String
    /// 0 … 1.
    var score: Double
    /// Why it matched, e.g. "beach, sunset, no people".
    var reason: String
    var state: State = .waiting
    var foundAt = Date()
    var addedAt: Date?
    /// Added by "Add matches automatically" rather than by the user.
    var addedAutomatically = false
}

/// A seed photo's analysis. Kept with the Smart Folder so it still works if the photo goes away
/// (seeds can be photos on the TV, files or art, not only Apple Photos).
struct SmartSeed: Codable, Hashable, Sendable {
    /// `PhotoOrigin.stableKey`, or a made-up key for files and TV photos.
    var key: String
    var analysis: ImageAnalysis
}

/// A theme learned from photos the user likes, and the photos found to match it.
struct SmartFolder: Codable, Identifiable, Sendable {
    enum Mode: String, Codable, CaseIterable, Identifiable, Sendable {
        /// Matches wait in the Smart Folder until the user ticks them through.
        case review
        /// New matches go to the TV on their own, a few a day.
        case autoAdd
        var id: String { rawValue }
        var label: String {
            switch self {
            case .review: return String(localized: "Let me review matches first")
            case .autoAdd: return String(localized: "Add matches to the TV automatically")
            }
        }
    }

    var id = UUID()
    var theme: ThemeCard
    var seeds: [SmartSeed]
    /// Apple Photos albums to look in; nil means the whole library.
    var albumIDs: [String]?
    var mode: Mode = .review
    /// Most photos added automatically in one day.
    var dailyLimit = 10
    var suggestions: [Suggestion] = []
    /// The TV this Smart Folder's photos go to.
    var tvID: UUID
    /// When the library was last searched; later index entries haven't been looked at yet.
    var checkedThrough: Date?
    var lastSearch: Date?
    var lastSearchSummary: String?

    var name: String { theme.name }

    var waiting: [Suggestion] { suggestions.filter { $0.state == .waiting } }
    var added: [Suggestion] { suggestions.filter { $0.state == .added } }
    var rejected: [Suggestion] { suggestions.filter { $0.state == .rejected } }

    /// Photos the matcher must not suggest again: already found (in any state) or used as seeds.
    var knownIDs: Set<String> {
        var ids = Set(suggestions.map(\.id))
        for seed in seeds where seed.key.hasPrefix("apple:") {
            ids.insert(String(seed.key.dropFirst("apple:".count)))
        }
        return ids
    }

    static let defaultDailyLimit = 10
    static let dailyLimitRange = 1...50
}

enum SmartFolderError: LocalizedError {
    case missing
    case tooFewSeeds
    case noIndex

    var errorDescription: String? {
        switch self {
        case .missing: return String(localized: "This Smart Folder no longer exists.")
        case .tooFewSeeds: return String(localized: "Pick at least \(SmartFolderStore.minimumSeeds) photos so there's a theme to learn.")
        case .noIndex: return String(localized: "Your Photos library hasn't been indexed yet.")
        }
    }
}

/// The Smart Folders, saved in ~/Library/Application Support/FrameUploader/SmartFolders/smart-folders.json.
/// Each one is also a connected album (`PhotoSource.Kind.smartFolder`), so the photos it adds go to
/// the TV on the same schedule as other albums.
@MainActor
final class SmartFolderStore: ObservableObject {
    static let shared = SmartFolderStore()

    nonisolated static let minimumSeeds = 5
    nonisolated static let maximumSeeds = 200

    @Published private(set) var folders: [SmartFolder] = []
    /// Smart Folders being searched right now, with a progress line.
    @Published private(set) var searching: [UUID: String] = [:]

    private let fileURL = LibraryIndex.directory.appendingPathComponent("smart-folders.json")

    init() {
        load()
    }

    func folder(_ id: UUID) -> SmartFolder? {
        folders.first { $0.id == id }
    }

    func folders(for tvID: UUID) -> [SmartFolder] {
        folders.filter { $0.tvID == tvID }
    }

    /// The connected album that carries this Smart Folder's photos to the TV.
    func source(for folder: SmartFolder) -> PhotoSource? {
        SourceStore.shared.sources.first { $0.kind == .smartFolder(id: folder.id) }
    }

    /// Saves a new Smart Folder and connects it to its TV.
    func add(_ folder: SmartFolder) {
        folders.append(folder)
        save()
        connect(folder)
    }

    func connect(_ folder: SmartFolder) {
        SourceStore.shared.connect(.smartFolder(id: folder.id), title: folder.name, tvID: folder.tvID)
    }

    func remove(_ id: UUID) {
        folders.removeAll { $0.id == id }
        save()
    }

    /// Changes the theme or settings. A changed theme searches the whole library again, keeping
    /// the photos already added or rejected; ones still waiting are found again if they still fit.
    func update(_ id: UUID, _ change: (inout SmartFolder) -> Void) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        let before = folders[index]
        change(&folders[index])
        var oldTheme = before.theme, newTheme = folders[index].theme
        oldTheme.name = ""
        newTheme.name = ""
        if newTheme != oldTheme || folders[index].albumIDs != before.albumIDs {
            folders[index].checkedThrough = nil
            folders[index].suggestions.removeAll { $0.state == .waiting }
        }
        if folders[index].name != before.name, let source = source(for: folders[index]) {
            SourceStore.shared.recordRefresh(source.id, title: folders[index].name, photoCount: nil, result: source.lastResult ?? "", failed: source.lastRefreshFailed)
        }
        save()
    }

    func setState(_ state: Suggestion.State, for photoIDs: Set<String>, in folderID: UUID) {
        guard let index = folders.firstIndex(where: { $0.id == folderID }) else { return }
        let now = Date()
        for i in folders[index].suggestions.indices where photoIDs.contains(folders[index].suggestions[i].id) {
            folders[index].suggestions[i].state = state
            if state == .added {
                folders[index].suggestions[i].addedAt = now
                folders[index].suggestions[i].addedAutomatically = false
            }
        }
        save()
    }

    func setSearching(_ line: String?, for id: UUID) {
        searching[id] = line
    }

    /// Adds what a search found and, in automatic mode, moves up to the day's limit of the best new
    /// matches straight to the TV. Returns how many were added automatically.
    @discardableResult
    func record(_ found: [Suggestion], checkedThrough: Date, in id: UUID) -> Int {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return 0 }
        var folder = folders[index]
        let known = Set(folder.suggestions.map(\.id))
        folder.suggestions += found.filter { !known.contains($0.id) }

        var autoAdded = 0
        if folder.mode == .autoAdd {
            let calendar = Calendar.current
            let addedToday = folder.suggestions.filter {
                $0.addedAutomatically && $0.addedAt.map { calendar.isDateInToday($0) } == true
            }.count
            var room = max(0, folder.dailyLimit - addedToday)
            let best = folder.suggestions.indices
                .filter { folder.suggestions[$0].state == .waiting }
                .sorted { folder.suggestions[$0].score > folder.suggestions[$1].score }
            let now = Date()
            for i in best where room > 0 {
                folder.suggestions[i].state = .added
                folder.suggestions[i].addedAt = now
                folder.suggestions[i].addedAutomatically = true
                room -= 1
                autoAdded += 1
            }
        }

        folder.checkedThrough = checkedThrough
        folder.lastSearch = Date()
        let waiting = folder.waiting.count
        var parts = [String(localized: "Found \(found.count) new matches")]
        if autoAdded > 0 { parts.append(String(localized: "\(autoAdded) added to the TV")) }
        if waiting > 0 { parts.append(String(localized: "\(waiting) waiting for you")) }
        folder.lastSearchSummary = parts.joined(separator: ", ") + "."
        folders[index] = folder
        save()
        return autoAdded
    }

    // MARK: - Saving

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        folders = (try? decoder.decode([SmartFolder].self, from: data)) ?? []
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(folders) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
