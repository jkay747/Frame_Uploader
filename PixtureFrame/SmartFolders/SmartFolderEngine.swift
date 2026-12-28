import AppKit
import CoreGraphics
import Foundation
import os

/// A photo offered as a seed: something the user likes, from anywhere in the app.
struct SeedInput: Sendable {
    /// `PhotoOrigin.stableKey`, or a made-up key for files and photos on the TV.
    var key: String
    var load: @Sendable () async throws -> CGImage

    init(origin: PhotoOrigin) {
        key = origin.stableKey ?? {
            if case .file(let url) = origin { return "file:" + url.path }
            return "photo:\(origin.hashValue)"
        }()
        load = { try await PhotoLoader.previewImage(for: origin, maxPixelSize: ImageAnalyzer.previewSize) }
    }

    init(key: String, image: CGImage) {
        self.key = key
        load = { image }
    }
}

/// Learns themes from seed photos and searches the library index for more like them.
@MainActor
enum SmartFolderEngine {
    private static let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "smart-folders")
    /// New photos a scheduled refresh indexes at most, so it finishes in a few minutes.
    static let refreshIndexLimit = 1500

    // MARK: - Learning a theme

    struct Draft {
        var seeds: [SmartSeed]
        var theme: ThemeCard
        /// The on-device model named the theme (rather than Vision labels alone).
        var namedByModel: Bool
    }

    /// Analyzes the seed photos and drafts a theme card. `progress` gets "done of total".
    static func draft(from inputs: [SeedInput], progress: @escaping @MainActor (Int, Int) -> Void) async throws -> Draft {
        var inputs = inputs
        if inputs.count > SmartFolderStore.maximumSeeds {
            // Spread the picks across the whole set rather than taking the first ones.
            let step = Double(inputs.count) / Double(SmartFolderStore.maximumSeeds)
            inputs = (0..<SmartFolderStore.maximumSeeds).map { inputs[Int(Double($0) * step)] }
        }
        guard inputs.count >= SmartFolderStore.minimumSeeds else { throw SmartFolderError.tooFewSeeds }

        var seeds: [SmartSeed] = []
        var images: [CGImage] = []
        var done = 0
        progress(0, inputs.count)
        await withTaskGroup(of: (SmartSeed, CGImage)?.self) { group in
            var queue = inputs[...]
            func addNext() {
                guard let next = queue.popFirst() else { return }
                group.addTask(priority: .userInitiated) {
                    guard !Task.isCancelled, let image = try? await next.load() else { return nil }
                    guard let analysis = try? ImageAnalyzer.analyze(image) else { return nil }
                    return (SmartSeed(key: next.key, analysis: analysis), image)
                }
            }
            for _ in 0..<4 { addNext() }
            while let result = await group.next() {
                done += 1
                progress(done, inputs.count)
                if let result {
                    seeds.append(result.0)
                    if images.count < 6 { images.append(result.1) }
                }
                addNext()
            }
        }
        try Task.checkCancellation()
        guard seeds.count >= SmartFolderStore.minimumSeeds else { throw SmartFolderError.tooFewSeeds }

        var theme = SmartMatcher.draftTheme(from: seeds)
        var namedByModel = false
        if let named = await ThemeModel.theme(seedImages: images, labels: SmartMatcher.commonLabels(of: seeds)) {
            theme.name = named.name
            if !named.tags.isEmpty { theme.tags = named.tags }
            namedByModel = true
        }
        return Draft(seeds: seeds, theme: theme, namedByModel: namedByModel)
    }

    // MARK: - Searching

    /// Looks through the index for photos that fit the folder: everything after a theme change,
    /// otherwise only photos indexed since the last search. Indexes new photos first (at most
    /// `indexLimit`; nil for all of them). Returns how many new matches were found.
    @discardableResult
    static func search(_ id: UUID, indexLimit: Int? = nil) async throws -> Int {
        let store = SmartFolderStore.shared
        guard store.searching[id] == nil else { return 0 }
        guard store.folder(id) != nil else { throw SmartFolderError.missing }
        store.setSearching(String(localized: "Checking your Photos library for new photos…"), for: id)
        defer { store.setSearching(nil, for: id) }

        let index = LibraryIndex.shared
        await index.update(limit: indexLimit)
        guard let folder = store.folder(id) else { throw SmartFolderError.missing }
        guard index.count > 0 else { throw SmartFolderError.noIndex }
        let startedAt = Date()

        store.setSearching(String(localized: "Looking for matches…"), for: id)
        var inScope: Set<String>?
        if let albumIDs = folder.albumIDs {
            inScope = await Task.detached(priority: .utility) {
                Set(LibraryIndex.libraryAssets(inAlbums: albumIDs).map(\.id))
            }.value
        }
        let known = folder.knownIDs
        let checkedThrough = folder.checkedThrough
        let candidates = index.photos.values.filter { photo in
            if known.contains(photo.id) { return false }
            if let inScope, !inScope.contains(photo.id) { return false }
            if let checkedThrough, photo.indexedAt <= checkedThrough { return false }
            return true
        }
        let matcher = SmartMatcher(theme: folder.theme, seeds: folder.seeds)
        var shortlist = await Task.detached(priority: .utility) {
            matcher.shortlist(Array(candidates))
        }.value

        if ThemeModel.isAvailable, !shortlist.isEmpty {
            let total = shortlist.count
            shortlist = await judge(shortlist, theme: folder.theme) { done in
                store.setSearching(String(localized: "Apple Intelligence is checking \(done) of \(total) likely matches…"), for: id)
            }
            shortlist.sort { $0.score > $1.score }
        }

        let existing = folder.added.compactMap { index.photo($0.id)?.analysis.vector.floats }
        let threshold = SimilarityLevel.current.threshold
        let matches = await Task.detached(priority: .utility) {
            SmartMatcher.collapseDuplicates(shortlist, existing: existing, threshold: threshold)
        }.value

        let found = matches.map { Suggestion(id: $0.photo.id, score: $0.score, reason: $0.reason) }
        store.record(found, checkedThrough: startedAt, in: id)
        log.info("Smart Folder search found \(found.count) match(es) among \(candidates.count) photo(s)")
        return found.count
    }

    /// Lets the on-device model look at each shortlisted photo. Photos it says don't fit are dropped;
    /// the rest get a blended score and its reason. If it can't answer, Vision's score stands.
    private static func judge(
        _ shortlist: [SmartMatcher.Match],
        theme: ThemeCard,
        progress: @MainActor (Int) -> Void
    ) async -> [SmartMatcher.Match] {
        var kept: [SmartMatcher.Match] = []
        for (offset, match) in shortlist.enumerated() {
            if Task.isCancelled { kept.append(contentsOf: shortlist[offset...]); break }
            progress(offset + 1)
            guard let image = try? await PhotoLibrary.previewImage(for: match.photo.id, maxPixelSize: 512),
                  let verdict = await ThemeModel.judge(image, theme: theme)
            else {
                kept.append(match)
                continue
            }
            guard verdict.fits else { continue }
            var judged = match
            judged.score = 0.5 * match.score + 0.5 * verdict.score
            if !verdict.reason.isEmpty { judged.reason = verdict.reason }
            kept.append(judged)
        }
        return kept
    }

    // MARK: - For the TV

    /// What a refresh puts on the TV: searches photos new since last time (and, in automatic mode,
    /// adds the day's best), then returns the photos added, oldest first.
    static func photosForTV(_ id: UUID) async throws -> (title: String, photoIDs: [String]) {
        do {
            try await search(id, indexLimit: refreshIndexLimit)
        } catch SmartFolderError.missing {
            throw SmartFolderError.missing
        } catch {
            // No index yet or nothing to search: the photos already added still go to the TV.
        }
        guard let folder = SmartFolderStore.shared.folder(id) else { throw SmartFolderError.missing }
        let added = folder.added.sorted { ($0.addedAt ?? .distantPast) < ($1.addedAt ?? .distantPast) }
        return (folder.name, added.map(\.id))
    }

    /// Puts a Smart Folder's added photos on its TV now, unless another upload is running (then the
    /// next scheduled refresh does it). Returns a note for the user when it couldn't.
    static func sendToTV(_ folder: SmartFolder, coordinator: UploadCoordinator) async -> String? {
        guard let source = SmartFolderStore.shared.source(for: folder) else {
            return String(localized: "This Smart Folder isn't connected to a TV.")
        }
        guard let tv = TVStore.shared.tv(folder.tvID), !tv.host.isEmpty else {
            return String(localized: "Set up the TV first. The photos will go up at its next refresh.")
        }
        guard !coordinator.isBusy else {
            return String(localized: "Another upload is running. The photos will go up at the next refresh.")
        }
        await coordinator.refresh([source.id], showSummary: true)
        return nil
    }
}
