import Foundation
import os
import Photos

/// One Apple Photos photo in the Smart Folders index.
struct IndexedPhoto: Codable, Sendable {
    /// PhotoKit local identifier.
    var id: String
    var created: Date?
    /// The photo's modification date when it was analyzed; a newer one means it's analyzed again.
    var modified: Date?
    var width: Int
    var height: Int
    /// When it joined the index, so Smart Folders only look at photos new since their last check.
    var indexedAt: Date
    var analysis: ImageAnalysis

    var isLandscape: Bool { width >= height }
}

/// A photo in the library that the index might cover: what PhotoKit says without loading pixels.
struct LibraryAsset: Sendable {
    var id: String
    var created: Date?
    var modified: Date?
    var width: Int
    var height: Int
}

/// The Smart Folders index of the Apple Photos library: a Vision fingerprint and scene labels for
/// each photo, made from small previews on this Mac. Nothing is sent anywhere.
///
/// Saved in ~/Library/Application Support/FrameUploader/SmartFolders/library-index.plist (about
/// 1 KB a photo). Screenshots, videos and photos too small for a 4K screen are never indexed.
@MainActor
final class LibraryIndex: ObservableObject {
    static let shared = LibraryIndex()

    /// Photos in the index.
    @Published private(set) var count = 0
    /// Photos in the library worth indexing, as of the last look.
    @Published private(set) var libraryCount: Int?
    @Published private(set) var isIndexing = false
    /// Photos analyzed so far in the current run, and how many it's working through.
    @Published private(set) var runDone = 0
    @Published private(set) var runTotal = 0
    @Published private(set) var lastError: String?

    private(set) var photos: [String: IndexedPhoto] = [:]
    private var task: Task<Void, Never>?
    private var loaded = false
    private var unsavedChanges = 0
    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "smart-folders")

    static let directory: URL = {
        let url = AppSupport.directory.appendingPathComponent("SmartFolders", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    private var fileURL: URL { Self.directory.appendingPathComponent("library-index.plist") }

    /// The shorter side a photo needs to fill a 4K screen without looking soft, give or take.
    nonisolated static let minimumShortSide = 1080
    nonisolated static let minimumLongSide = 1600

    // MARK: - Reading

    func load() async {
        guard !loaded else { return }
        loaded = true
        let url = fileURL
        let saved = await Task.detached(priority: .utility) { () -> [IndexedPhoto] in
            guard let data = try? Data(contentsOf: url) else { return [] }
            return (try? PropertyListDecoder().decode([IndexedPhoto].self, from: data)) ?? []
        }.value
        // Anything indexed while loading wins over the saved copy.
        for photo in saved where photos[photo.id] == nil {
            photos[photo.id] = photo
        }
        count = photos.count
    }

    func photo(_ id: String) -> IndexedPhoto? { photos[id] }

    var isComplete: Bool {
        guard let libraryCount else { return false }
        return count >= libraryCount
    }

    var statusLine: String {
        if isIndexing {
            return String(localized: "Indexing your Photos library: \(runDone.formatted()) of \(runTotal.formatted()) new photos…")
        }
        if let libraryCount {
            if count >= libraryCount { return String(localized: "\(count.formatted()) photos indexed. The index is up to date.") }
            return String(localized: "\(count.formatted()) of \(libraryCount.formatted()) photos indexed.")
        }
        return count == 0 ? String(localized: "Your Photos library hasn't been indexed yet.") : String(localized: "\(count.formatted()) photos indexed.")
    }

    // MARK: - Indexing

    /// Indexes photos that are new or changed since the last run, in the background. Does nothing if
    /// a run is already going.
    func start() {
        guard task == nil else { return }
        task = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.run(limit: nil)
            self.task = nil
        }
    }

    /// Stops the current run. What's done so far is kept; starting again picks up where it left off.
    func pause() {
        task?.cancel()
    }

    /// Indexes new photos (at most `limit`, so a scheduled refresh doesn't run for an hour) and waits
    /// for it to finish. If a run is already going, waits for that instead.
    func update(limit: Int?) async {
        if let task {
            await task.value
            return
        }
        let job = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.run(limit: limit)
        }
        task = job
        await job.value
        task = nil
    }

    /// Forgets the whole index (Smart Folders keep their themes and choices).
    func erase() {
        task?.cancel()
        photos = [:]
        count = 0
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func run(limit: Int?) async {
        await load()
        guard await PhotoLibrary.requestAccess() else {
            lastError = PhotoLibraryError.accessDenied.localizedDescription
            return
        }
        lastError = nil
        let assets = await Task.detached(priority: .utility) { Self.libraryAssets() }.value
        libraryCount = assets.count

        // Photos taken out of the library leave the index too.
        let current = Set(assets.map(\.id))
        let removed = photos.keys.filter { !current.contains($0) }
        if !removed.isEmpty {
            for id in removed { photos[id] = nil }
            unsavedChanges += removed.count
        }

        var todo = assets.filter { asset in
            guard let known = photos[asset.id] else { return true }
            return (asset.modified ?? .distantPast) > (known.modified ?? .distantPast)
        }
        // Photos indexed before the boring-photo measurements existed are analyzed again, after new ones.
        let stale = assets.filter { asset in
            guard let known = photos[asset.id] else { return false }
            return known.analysis.quality == nil && (asset.modified ?? .distantPast) <= (known.modified ?? .distantPast)
        }
        todo += stale
        if let limit, todo.count > limit { todo = Array(todo.prefix(limit)) }
        count = photos.count
        guard !todo.isEmpty else {
            await saveIfNeeded(force: !removed.isEmpty)
            return
        }

        isIndexing = true
        runDone = 0
        runTotal = todo.count
        log.info("Indexing \(todo.count) photo(s) for Smart Folders")
        defer { isIndexing = false }

        await withTaskGroup(of: IndexedPhoto?.self) { group in
            var queue = todo[...]
            func addNext() {
                guard let asset = queue.popFirst() else { return }
                group.addTask(priority: .utility) {
                    guard !Task.isCancelled else { return nil }
                    return await Self.analyze(asset)
                }
            }
            for _ in 0..<4 { addNext() }
            while let result = await group.next() {
                runDone += 1
                if let result {
                    photos[result.id] = result
                    unsavedChanges += 1
                }
                if runDone % 25 == 0 { count = photos.count }
                if unsavedChanges >= 1000 { await saveIfNeeded(force: true) }
                if !Task.isCancelled { addNext() }
            }
        }
        count = photos.count
        await saveIfNeeded(force: true)
    }

    private nonisolated static func analyze(_ asset: LibraryAsset) async -> IndexedPhoto? {
        do {
            let image = try await PhotoLibrary.previewImage(for: asset.id, maxPixelSize: ImageAnalyzer.previewSize)
            let analysis = try await Task.detached(priority: .utility) {
                try ImageAnalyzer.analyze(image)
            }.value
            return IndexedPhoto(
                id: asset.id,
                created: asset.created,
                modified: asset.modified,
                width: asset.width,
                height: asset.height,
                indexedAt: Date(),
                analysis: analysis
            )
        } catch {
            return nil
        }
    }

    private func saveIfNeeded(force: Bool) async {
        guard force || unsavedChanges > 0 else { return }
        unsavedChanges = 0
        let snapshot = Array(photos.values)
        let url = fileURL
        await Task.detached(priority: .utility) {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            guard let data = try? encoder.encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }.value
    }

    // MARK: - The library

    /// Every still photo in the library big enough for the TV, newest first. Screenshots are left out.
    nonisolated static func libraryAssets(inAlbums albumIDs: [String]? = nil) -> [LibraryAsset] {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]

        var assets: [LibraryAsset] = []
        var seen: Set<String> = []
        func collect(_ result: PHFetchResult<PHAsset>) {
            result.enumerateObjects { asset, _, _ in
                guard !asset.mediaSubtypes.contains(.photoScreenshot) else { return }
                let short = min(asset.pixelWidth, asset.pixelHeight)
                let long = max(asset.pixelWidth, asset.pixelHeight)
                guard short >= minimumShortSide || long >= minimumLongSide else { return }
                guard seen.insert(asset.localIdentifier).inserted else { return }
                assets.append(LibraryAsset(
                    id: asset.localIdentifier,
                    created: asset.creationDate,
                    modified: asset.modificationDate,
                    width: asset.pixelWidth,
                    height: asset.pixelHeight
                ))
            }
        }

        if let albumIDs {
            let albums = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: albumIDs, options: nil)
            albums.enumerateObjects { album, _, _ in
                collect(PHAsset.fetchAssets(in: album, options: options))
            }
        } else {
            collect(PHAsset.fetchAssets(with: options))
        }
        return assets
    }
}
