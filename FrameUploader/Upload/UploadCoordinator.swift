import Foundation
import Network
import os
import SwiftUI

struct UploadSummary: Identifiable {
    let id = UUID()
    var uploaded = 0
    var alreadyOnTV = 0
    var removed = 0
    var slideshowMessage: String?
    var notes: [String] = []
    var stopReason: String?
    var cancelled = false
    /// The batch stopped because the TV couldn't be found or stopped answering. The details are
    /// logged; the window only shows a short message.
    var tvUnreachable = false
    var bytesSent = 0
    var elapsed: Duration = .zero
    var reconnects = 0
    /// Each photo that didn't make it, with the reason.
    var failures: [(name: String, reason: String)] = []
    /// Replaces the usual title, e.g. for a refresh of several albums.
    var titleOverride: String?

    var failed: Int { failures.count }

    /// True when the TV couldn't be reached or the batch broke off.
    var didNotFinish: Bool { cancelled || stopReason != nil }

    /// One line for the Connected Albums list.
    var shortDescription: String {
        if cancelled { return "Stopped before it finished." }
        if tvUnreachable { return "Couldn't reach the Frame. Check that it's on and connected to the network." }
        if let stopReason { return stopReason }
        var parts: [String] = []
        if uploaded > 0 { parts.append("\(uploaded) new") }
        if removed > 0 { parts.append("\(removed) removed") }
        if alreadyOnTV > 0 { parts.append("\(alreadyOnTV) unchanged") }
        if failed > 0 { parts.append("\(failed) failed") }
        return parts.isEmpty ? "Nothing to change." : parts.joined(separator: ", ") + "."
    }

    var title: String {
        if let titleOverride { return titleOverride }
        if cancelled { return "Upload cancelled" }
        if tvUnreachable { return "Couldn't reach your Frame" }
        if stopReason != nil { return "Upload stopped" }
        if failed > 0 { return "Upload finished with problems" }
        return "Upload complete"
    }

    var message: String {
        if tvUnreachable { return unreachableMessage }
        var lines: [String] = []
        if let stopReason { lines.append(stopReason) }
        if uploaded > 0 { lines.append("Uploaded \(uploaded) photo\(uploaded == 1 ? "" : "s").") }
        if alreadyOnTV > 0 { lines.append("\(alreadyOnTV) already on the TV, so skipped.") }
        if failed > 0 {
            lines.append("\(failed) photo\(failed == 1 ? "" : "s") didn't upload:")
            let shown = 8
            for failure in failures.prefix(shown) {
                lines.append("• \(failure.name): \(failure.reason)")
            }
            if failures.count > shown {
                lines.append("• …and \(failures.count - shown) more. Each one is marked in the window with its reason.")
            }
        }
        if uploaded > 0 {
            let megabytes = Double(bytesSent) / 1_000_000
            let seconds = Double(elapsed.components.seconds)
            let perPhoto = seconds / Double(uploaded + alreadyOnTV)
            lines.append(String(format: "Sent %.1f MB in %.0f s (about %.1f s per photo).", megabytes, seconds, perPhoto))
        }
        if removed > 0 { lines.append("Removed \(removed) photo\(removed == 1 ? "" : "s") from earlier uploads.") }
        if let slideshowMessage { lines.append(slideshowMessage) }
        if reconnects > 0 {
            lines.append("The connection to the TV dropped and was restored \(reconnects == 1 ? "once" : "\(reconnects) times").")
        }
        lines += notes
        if lines.isEmpty { lines.append("Nothing was uploaded.") }
        return lines.joined(separator: "\n")
    }

    /// Short and non-technical: how many photos didn't make it, and what to check.
    private var unreachableMessage: String {
        func photos(_ count: Int) -> String { "\(count) photo\(count == 1 ? "" : "s")" }
        let outcome: String
        switch (uploaded, failed) {
        case (0, 0): outcome = "Your photos weren't uploaded."
        case (0, _): outcome = "Failed to upload \(photos(failed))."
        default: outcome = "Uploaded \(photos(uploaded)), but failed to upload \(photos(failed))."
        }
        return """
        \(outcome)

        Please check that your Frame is turned on and connected to the same network as this Mac, then try again.

        Tip: if the Frame drops off the network in Art Mode, turn on “Power On with Mobile” in the TV's Settings › General › Network › Expert Settings.
        """
    }
}

@MainActor
final class UploadCoordinator: ObservableObject {
    @Published private(set) var items: [PhotoItem] = []
    @Published private(set) var isWorking = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var statusText = ""
    @Published var summary: UploadSummary?
    /// Looking through the list for photos that resemble each other.
    @Published private(set) var isFindingSimilar = false
    /// Photos found in folders or albums the user just added, waiting for them to pick which to keep.
    @Published var pendingSelection: PendingSelection?

    let previews = PreviewLoader()
    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "upload")
    private let registry = UploadRegistry.shared
    private let adjustments = AdjustmentStore.shared
    private let sourceStore = SourceStore.shared
    private let tvStore = TVStore.shared
    /// The TV of the last upload by hand, so "Retry Failed" goes to the same one.
    private var lastUploadTVID: UUID?
    private var knownOrigins: Set<PhotoOrigin> = []
    private var uploadTask: Task<Void, Never>?
    private var similarTask: Task<Void, Never>?
    /// Feature prints already worked out, so a re-check only looks at new photos.
    private var featurePrints: [PhotoItem.ID: FeaturePrint] = [:]
    /// Photos whose feature print couldn't be made; they're never flagged.
    private var unprintable: Set<PhotoItem.ID> = []
    /// Photos this app left out because they looked like another; brought back if that stops being true.
    private var similarSkipped: Set<PhotoItem.ID> = []
    /// Similar photos the user chose to upload anyway; a re-check leaves them included.
    private var similarOverrides: Set<PhotoItem.ID> = []
    /// Photos the user chose to keep over the others in their set.
    private var preferredKeepers: Set<PhotoItem.ID> = []
    /// Public-domain works mixed into the list at random by the "Mix in public domain art" checkbox.
    @Published private(set) var mixedInArt: Set<PhotoItem.ID> = []
    @Published private(set) var isMixingInArt = false
    private var mixInTask: Task<Void, Never>?

    var includedCount: Int { items.filter(\.isIncluded).count }
    /// Photos flagged as looking like another photo in the list.
    var similarCount: Int { items.filter(\.isSimilarDuplicate).count }
    /// An upload or refresh is running.
    var isBusy: Bool { uploadTask != nil || isWorking }
    var failedCount: Int { items.filter { $0.isIncluded && $0.status.failureReason != nil }.count }

    // MARK: - Adding and removing photos

    func add(urls: [URL]) {
        guard !urls.isEmpty else { return }
        let title = urls.count == 1
            ? "Choose Photos from “\(urls[0].lastPathComponent)”"
            : "Choose Photos from \(urls.count) Folders"
        pendingSelection = PendingSelection(title: title) { [weak self] in
            let scan = await Task.detached(priority: .userInitiated) {
                FolderScanner.scan(urls)
            }.value
            if let skipped = scan.skippedSummary { self?.statusText = skipped }
            let found = scan.files.map { url in
                PhotoItem(origin: .file(url), name: url.lastPathComponent, group: url.deletingLastPathComponent().lastPathComponent)
            }
            return self?.notInList(found) ?? []
        }
    }

    func addAlbums(_ albumIDs: [String]) {
        guard !albumIDs.isEmpty else { return }
        pendingSelection = PendingSelection(title: "Choose Photos from Your Albums") { [weak self] in
            // Reading file names from Photos is slow for big albums; keep it off the main thread.
            let found = await Task.detached(priority: .userInitiated) {
                albumIDs.flatMap { albumID -> [PhotoItem] in
                    let title = PhotoLibrary.albumTitle(albumID)
                    return PhotoLibrary.assets(inAlbum: albumID).map {
                        PhotoItem(origin: .library($0.id), name: $0.name, group: title)
                    }
                }
            }.value
            return self?.notInList(found) ?? []
        }
    }

    /// Adds the photos the user ticked in the selection sheet to the list.
    func addSelected(_ result: PhotoSelectionResult) {
        append(result.selected, featurePrints: result.featurePrints, keptByUser: result.similarKeptByUser)
    }

    /// Photos that aren't in the list yet, each once.
    private func notInList(_ found: [PhotoItem]) -> [PhotoItem] {
        var seen = knownOrigins
        return found.filter { seen.insert($0.origin).inserted }
    }

    /// `featurePrints` were already worked out while choosing photos, so they needn't be redone.
    /// `keptByUser` are photos flagged as similar that the user chose to upload anyway.
    private func append(
        _ newItems: [PhotoItem],
        featurePrints prints: [PhotoItem.ID: FeaturePrint] = [:],
        keptByUser: Set<PhotoItem.ID> = []
    ) {
        var added = 0
        for var item in newItems where !knownOrigins.contains(item.origin) {
            knownOrigins.insert(item.origin)
            if let print = prints[item.id] { featurePrints[item.id] = print }
            if keptByUser.contains(item.id) { similarOverrides.insert(item.id) }
            // Bring back the crop chosen for this photo in an earlier session.
            item.adjustment = adjustments.adjustment(for: item.origin)
            items.append(item)
            added += 1
        }
        if added > 0 {
            statusText = "\(items.count) photo\(items.count == 1 ? "" : "s") ready."
            if UserDefaults.standard.bool(forKey: SettingsKey.skipSimilar) {
                findSimilarPhotos()
            }
        }
    }

    // MARK: - Public domain art

    /// Adds works picked in the Public Domain Art window to the end of the list.
    func addArt(_ works: [ArtWork]) {
        append(works.map { $0.photoItem() })
    }

    /// Replaces any mixed-in art with `count` works picked at random from `source`
    /// (see `ArtMixIn.Source`), placed at random spots in the list.
    func mixInArt(count: Int, from source: String) {
        guard !isWorking else { return }
        mixInTask?.cancel()
        removeMixedInArt()
        isMixingInArt = true
        mixInTask = Task {
            defer { if !Task.isCancelled { isMixingInArt = false } }
            do {
                let works = try await ArtMixIn.pick(count, from: source)
                guard !Task.isCancelled, !isWorking else { return }
                insertRandomly(works)
            } catch {
                guard !Task.isCancelled else { return }
                statusText = "Couldn't mix in art: \(error.localizedDescription)"
            }
        }
    }

    /// Takes the mixed-in art back out of the list.
    func removeMixedInArt() {
        mixInTask?.cancel()
        mixInTask = nil
        isMixingInArt = false
        guard !mixedInArt.isEmpty, !isWorking else { return }
        let removing = mixedInArt
        for item in items where removing.contains(item.id) {
            knownOrigins.remove(item.origin)
        }
        let wasGrouped = items.contains { removing.contains($0.id) && $0.similarKeeper != nil }
        items.removeAll { removing.contains($0.id) }
        forgetSimilarity(of: Array(removing))
        mixedInArt = []
        if wasGrouped { regroupSimilar() }
    }

    private func insertRandomly(_ works: [ArtWork]) {
        var added = 0
        for work in works {
            var item = work.photoItem(group: "Mixed in · \(work.institution)")
            guard !knownOrigins.contains(item.origin) else { continue }
            knownOrigins.insert(item.origin)
            item.adjustment = adjustments.adjustment(for: item.origin)
            items.insert(item, at: Int.random(in: 0...items.count))
            mixedInArt.insert(item.id)
            added += 1
        }
        guard added > 0 else { return }
        statusText = "Mixed in \(added) public domain work\(added == 1 ? "" : "s")."
        if UserDefaults.standard.bool(forKey: SettingsKey.skipSimilar) {
            findSimilarPhotos()
        }
    }

    /// Changes how one photo fills the screen; its preview refreshes on its own.
    func setAdjustment(_ adjustment: PhotoAdjustment, for id: PhotoItem.ID) {
        guard !isWorking, let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].adjustment = adjustment
        adjustments.set(adjustment, for: items[index].origin)
        // A new crop is a new version for the TV, so clear any earlier result for this photo.
        if items[index].status != .pending {
            items[index].status = .pending
        }
    }

    func toggleIncluded(_ id: PhotoItem.ID) {
        guard !isWorking, let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].isIncluded.toggle()
        // Remember the user's choice so the next similarity check doesn't undo it.
        similarSkipped.remove(id)
        if items[index].isSimilarDuplicate, items[index].isIncluded {
            similarOverrides.insert(id)
        } else {
            similarOverrides.remove(id)
        }
    }

    func remove(_ id: PhotoItem.ID) {
        guard !isWorking, let index = items.firstIndex(where: { $0.id == id }) else { return }
        knownOrigins.remove(items[index].origin)
        let wasGrouped = items[index].similarKeeper != nil
        items.remove(at: index)
        mixedInArt.remove(id)
        forgetSimilarity(of: [id])
        // Removing the kept photo of a set promotes the next one.
        if wasGrouped { regroupSimilar() }
    }

    func clear() {
        guard !isWorking else { return }
        stopFindingSimilar()
        featurePrints = [:]
        unprintable = []
        similarSkipped = []
        similarOverrides = []
        preferredKeepers = []
        mixInTask?.cancel()
        mixInTask = nil
        isMixingInArt = false
        mixedInArt = []
        items = []
        knownOrigins = []
        previews.removeAll()
        statusText = ""
        progress = 0
    }

    // MARK: - Similar photos

    /// Looks for photos that resemble each other (bursts, re-saved copies, near-identical shots) and
    /// leaves out all but one of each set. Only new photos need their contents analyzed.
    func findSimilarPhotos() {
        guard !isWorking else { return }
        stopFindingSimilar()
        let pending = items
            .filter { featurePrints[$0.id] == nil && !unprintable.contains($0.id) }
            .map { (id: $0.id, origin: $0.origin) }
        guard !pending.isEmpty else {
            regroupSimilar(announce: true)
            return
        }
        isFindingSimilar = true
        let total = pending.count
        similarTask = Task {
            await withTaskGroup(of: (PhotoItem.ID, FeaturePrint?).self) { group in
                var queue = pending[...]
                func addNext() {
                    guard let next = queue.popFirst() else { return }
                    group.addTask {
                        guard !Task.isCancelled else { return (next.id, nil) }
                        do {
                            let image = try await PhotoLoader.previewImage(for: next.origin, maxPixelSize: SimilarPhotoFinder.previewSize)
                            let print = try await Task.detached(priority: .utility) {
                                try SimilarPhotoFinder.featurePrint(of: image)
                            }.value
                            return (next.id, print)
                        } catch {
                            return (next.id, nil)
                        }
                    }
                }
                for _ in 0..<4 { addNext() }
                var done = 0
                while let (id, print) = await group.next() {
                    guard !Task.isCancelled else { continue }
                    done += 1
                    recordFeaturePrint(print, for: id, done: done, of: total)
                    addNext()
                }
            }
            guard !Task.isCancelled else { return }
            isFindingSimilar = false
            similarTask = nil
            regroupSimilar(announce: true)
        }
    }

    private func recordFeaturePrint(_ print: FeaturePrint?, for id: PhotoItem.ID, done: Int, of total: Int) {
        // The photo may have been removed while it was being analyzed.
        guard items.contains(where: { $0.id == id }) else { return }
        if let print {
            featurePrints[id] = print
        } else {
            unprintable.insert(id)
        }
        if !isWorking {
            statusText = "Looking for similar photos… \(done) of \(total)"
        }
    }

    private func stopFindingSimilar() {
        similarTask?.cancel()
        similarTask = nil
        isFindingSimilar = false
    }

    /// Takes away every similarity flag and puts back the photos that were left out because of one.
    func clearSimilarFlags() {
        guard !isWorking else { return }
        stopFindingSimilar()
        for index in items.indices {
            if similarSkipped.contains(items[index].id) {
                items[index].isIncluded = true
            }
            items[index].similarKeeper = nil
        }
        similarSkipped = []
        similarOverrides = []
        statusText = "\(items.count) photo\(items.count == 1 ? "" : "s") ready."
    }

    /// Uploads this photo instead of the one kept from its set of similar photos.
    func keepInstead(_ id: PhotoItem.ID) {
        guard !isWorking, let item = items.first(where: { $0.id == id }), let oldKeeper = item.similarKeeper else { return }
        preferredKeepers.remove(oldKeeper)
        preferredKeepers.insert(id)
        similarOverrides.remove(id)
        regroupSimilar()
    }

    /// The other photos in a photo's set of similar photos.
    func similarPhotos(to id: PhotoItem.ID) -> [PhotoItem] {
        guard let keeper = items.first(where: { $0.id == id })?.similarKeeper else { return [] }
        return items.filter { $0.similarKeeper == keeper && $0.id != id }
    }

    /// Groups the photos from their feature prints and updates which ones are left out.
    private func regroupSimilar(announce: Bool = false) {
        guard !isWorking, UserDefaults.standard.bool(forKey: SettingsKey.skipSimilar) else { return }
        // Photos the user picked to keep go first, so they lead their sets; the rest keep list order.
        let ordered = items.filter { preferredKeepers.contains($0.id) } + items.filter { !preferredKeepers.contains($0.id) }
        let prints = ordered.compactMap { item in featurePrints[item.id].map { (id: item.id, print: $0) } }
        let keeperOf = SimilarPhotoFinder.groups(prints, threshold: SimilarityLevel.current.threshold)

        for index in items.indices {
            let id = items[index].id
            items[index].similarKeeper = keeperOf[id]
            if items[index].isSimilarDuplicate {
                if items[index].isIncluded, !similarOverrides.contains(id) {
                    items[index].isIncluded = false
                    similarSkipped.insert(id)
                }
            } else if similarSkipped.contains(id) {
                items[index].isIncluded = true
                similarSkipped.remove(id)
            }
        }

        if announce {
            let flagged = similarCount
            let sets = Set(items.compactMap { $0.isSimilarDuplicate ? $0.similarKeeper : nil }).count
            statusText = flagged == 0
                ? "No similar photos found."
                : "Found \(flagged) photo\(flagged == 1 ? "" : "s") that look like others (\(sets) set\(sets == 1 ? "" : "s")); skipping \(flagged == 1 ? "it" : "them") unless you choose otherwise."
        }
    }

    private func forgetSimilarity(of ids: [PhotoItem.ID]) {
        for id in ids {
            featurePrints[id] = nil
            unprintable.remove(id)
            similarSkipped.remove(id)
            similarOverrides.remove(id)
            preferredKeepers.remove(id)
        }
    }

    // MARK: - Uploading

    /// Uploads the ticked photos to the TV the window is working with.
    func startUpload() {
        start(targets: items.filter(\.isIncluded), options: .current(for: tvStore.activeTV))
    }

    /// Uploads only the photos that failed last time.
    func retryFailed() {
        var options = UploadOptions.current(for: tvStore.tv(lastUploadTVID) ?? tvStore.activeTV)
        // A retry is a partial batch: "replace previous" would delete the photos that did upload.
        options.replacePrevious = false
        start(targets: items.filter { $0.isIncluded && $0.status.failureReason != nil }, options: options)
    }

    // MARK: - Connected albums

    /// Offers a connected album's current photos for the window, to look at or upload by hand.
    /// Photos left out of the album's uploads start unticked.
    func addSource(_ source: PhotoSource) {
        pendingSelection = PendingSelection(
            title: "Choose Photos from “\(source.title)”",
            excludedKeys: source.excludedKeys ?? []
        ) { [weak self] in
            let snapshot = try await SourceStore.currentPhotos(of: source)
            return self?.notInList(snapshot.items) ?? []
        }
    }

    /// Makes the TV match each album: sends photos that are new, removes ones that left the album.
    /// Albums in `clearing` (not scheduled for today) come off the TV instead, after the others are up,
    /// so a photo that's in both stays put. `slideshow` is the day schedule's slideshow, if it's on.
    /// Returns false if it couldn't start (another upload is running) or any album failed.
    /// All the albums must be connected to the same TV; the day's slideshow is started on that TV.
    @discardableResult
    func refresh(
        _ sourceIDs: [UUID],
        clearing: [UUID] = [],
        slideshow: DaySlideshow? = nil,
        showSummary: Bool
    ) async -> Bool {
        let tvID = (sourceIDs + clearing).lazy.compactMap { self.sourceStore.source($0)?.tvID }.first ?? tvStore.activeTVID
        guard uploadTask == nil, !sourceIDs.isEmpty || !clearing.isEmpty else { return false }
        let task = Task { () -> Bool in
            var results: [(title: String, summary: UploadSummary)] = []
            var allSucceeded = true
            var removedForDay = 0
            for id in sourceIDs {
                guard !Task.isCancelled, let source = sourceStore.source(id) else { break }
                let outcome = await refreshOne(source, slideshow: slideshow)
                results.append((source.title, outcome))
                if outcome.didNotFinish || outcome.failed > 0 { allSucceeded = false }
                if outcome.cancelled { break }
            }
            for id in clearing {
                guard !Task.isCancelled, let source = sourceStore.source(id) else { break }
                let outcome = await clearForDay(source)
                results.append((source.title, outcome))
                removedForDay += outcome.removed
                if outcome.didNotFinish { allSucceeded = false }
            }
            if let slideshow, !Task.isCancelled, slideshow.isNewDay || removedForDay > 0 {
                if let problem = await startDaySlideshow(shuffle: slideshow.shuffle, tvID: tvID) {
                    var note = UploadSummary()
                    note.stopReason = problem
                    results.append(("Slideshow", note))
                    allSucceeded = false
                }
            }
            if showSummary { summary = Self.combine(results) }
            return allSucceeded
        }
        uploadTask = Task {
            await withTaskCancellationHandler {
                _ = await task.value
            } onCancel: {
                task.cancel()
            }
        }
        let succeeded = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        uploadTask = nil
        return succeeded
    }

    /// Takes an album that isn't scheduled for today off the TV. It stays connected and comes back on its days.
    private func clearForDay(_ source: PhotoSource) async -> UploadSummary {
        var summary = UploadSummary()
        let days = DaySchedule.describe(source.days ?? DaySchedule.allDays)
        do {
            summary.removed = try await removeAlbumPhotos(of: source)
            let what = summary.removed == 0 ? "" : " Removed \(summary.removed) photo\(summary.removed == 1 ? "" : "s")."
            sourceStore.recordRefresh(source.id, title: nil, photoCount: nil, result: "Not on the TV today (shown: \(days)).\(what)", failed: false)
        } catch {
            summary.stopReason = "Couldn't take it off the TV for today: \(error.localizedDescription)"
            sourceStore.recordRefresh(source.id, title: nil, photoCount: nil, result: summary.stopReason!, failed: true)
        }
        return summary
    }

    /// Removes an album's photos from the TV, except ones that another album or a manual upload still
    /// wants, and forgets that the album sent them. Returns how many were removed.
    private func removeAlbumPhotos(of source: PhotoSource) async throws -> Int {
        let owner = UploadOwner.source(source.id)
        // Nothing of this album's is on the TV (it's been off for days): no need to wake the TV.
        let tvID = source.tvID ?? tvStore.activeTVID
        let tvKey = tvID.uuidString
        if registry.records(for: tvKey, ownedBy: owner).isEmpty { return 0 }
        isWorking = true
        defer { isWorking = false }
        statusText = "Connecting to \(tvStore.label(for: tvID))…"
        let (connected, _) = try await connectToTV(tvID)
        do {
            let onTV = Set(try await connected.contentIDs())
            let plan = registry.releasePlan(for: owner, keeping: [], host: tvKey)
            let toDelete = plan.delete.filter { onTV.contains($0) }
            if !toDelete.isEmpty {
                statusText = "Removing \(toDelete.count) photo\(toDelete.count == 1 ? "" : "s") from “\(source.title)”…"
                try await connected.delete(contentIDs: toDelete)
            }
            await connected.disconnect()
            registry.release(plan.release, from: owner, host: tvKey)
            TVPhotoIndex.shared.update(tvID: tvID, removing: toDelete)
            return toDelete.count
        } catch {
            await connected.disconnect()
            throw error
        }
    }

    /// Plays the day's photos: turns the slideshow on, shuffled or in order. Returns a problem, if any.
    private func startDaySlideshow(shuffle: Bool, tvID: UUID) async -> String? {
        guard let tv = tvStore.tv(tvID) else { return nil }
        isWorking = true
        defer { isWorking = false }
        let minutes = UploadOptions.current(for: tv).slideshowMinutes
        do {
            statusText = "Updating Art Mode…"
            let (connected, _) = try await connectToTV(tvID)
            do {
                try await connected.setSlideshow(minutes: minutes, shuffle: shuffle)
                await connected.disconnect()
                return nil
            } catch {
                await connected.disconnect()
                throw error
            }
        } catch {
            return "Couldn't start today's slideshow: \(error.localizedDescription)"
        }
    }

    private func refreshOne(_ source: PhotoSource, slideshow: DaySlideshow? = nil) async -> UploadSummary {
        statusText = "Reading “\(source.title)” from \(source.serviceName)…"
        let snapshot: SourceStore.Snapshot
        do {
            snapshot = try await SourceStore.currentPhotos(of: source)
        } catch {
            var summary = UploadSummary()
            summary.stopReason = "Couldn't read the album: \(error.localizedDescription)"
            sourceStore.recordRefresh(source.id, title: nil, photoCount: nil, result: summary.stopReason!, failed: true)
            return summary
        }
        guard !snapshot.items.isEmpty else {
            // Leave the TV alone: an empty read is more likely a hiccup than an emptied album.
            var summary = UploadSummary()
            summary.notes.append("The album has no photos right now, so nothing on the TV was changed.")
            sourceStore.recordRefresh(source.id, title: snapshot.title, photoCount: 0, result: "The album is empty; nothing changed.", failed: false)
            return summary
        }

        // Photos the user unticked for this album stay off the TV; if that's all of them, clear it.
        let excluded = source.excludedKeys ?? []
        let wanted = snapshot.items.filter { item in
            guard let key = item.origin.stableKey else { return true }
            return !excluded.contains(key)
        }
        guard !wanted.isEmpty else {
            var summary = UploadSummary()
            do {
                summary.removed = try await removeAlbumPhotos(of: source)
            } catch {
                summary.stopReason = "Couldn't update the TV: \(error.localizedDescription)"
            }
            let result = summary.stopReason ?? "Every photo is unticked, so none are on the TV."
            sourceStore.recordRefresh(source.id, title: snapshot.title, photoCount: snapshot.items.count, result: result, failed: summary.stopReason != nil)
            return summary
        }

        guard let tv = tvStore.tv(source.tvID) else {
            var summary = UploadSummary()
            summary.stopReason = "This album's TV has been removed."
            return summary
        }
        var options = UploadOptions.current(for: tv)
        options.owner = .source(source.id)
        options.skipDuplicates = true
        options.replacePrevious = true
        options.isRefresh = true
        options.label = snapshot.title
        if let slideshow {
            // The day schedule always plays the day's photos as a slideshow, in the day's order.
            options.slideshowEnabled = true
            options.slideshowShuffle = slideshow.shuffle
        }
        let summary = await runUpload(targets: wanted, options: options)
        sourceStore.recordRefresh(
            source.id,
            title: snapshot.title,
            photoCount: snapshot.items.count,
            result: summary.shortDescription,
            failed: summary.didNotFinish || summary.failed > 0
        )
        return summary
    }

    private static func combine(_ results: [(title: String, summary: UploadSummary)]) -> UploadSummary {
        guard results.count > 1 else {
            var single = results.first?.summary ?? UploadSummary()
            if let title = results.first?.title { single.titleOverride = "Refreshed “\(title)”" }
            if single.tvUnreachable { single.titleOverride = nil } else if single.didNotFinish { single.titleOverride = "Refresh stopped" }
            return single
        }
        var combined = UploadSummary()
        combined.titleOverride = results.contains { $0.summary.didNotFinish || $0.summary.failed > 0 }
            ? "Refresh finished with problems" : "Refresh complete"
        combined.notes = results.map { "• \($0.title): \($0.summary.shortDescription)" }
        combined.cancelled = results.contains { $0.summary.cancelled }
        return combined
    }

    /// Disconnects an album. Its photos are either removed from the TV (unless something else
    /// still wants them) or kept and treated as manual uploads from then on.
    func disconnect(_ source: PhotoSource, removePhotos: Bool) async -> String? {
        guard removePhotos else {
            registry.convertToManual(sourceID: source.id)
            sourceStore.remove(source.id)
            return nil
        }
        guard uploadTask == nil else { return "Wait for the current upload to finish, then try again." }
        do {
            let removed = try await removeAlbumPhotos(of: source)
            sourceStore.remove(source.id)
            statusText = removed == 0 ? "Disconnected “\(source.title)”." : "Disconnected “\(source.title)” and removed \(removed) photo\(removed == 1 ? "" : "s") from the TV."
            return nil
        } catch {
            statusText = ""
            return "Couldn't remove the photos from the TV, so the album is still connected: \(error.localizedDescription)"
        }
    }

    private func start(targets: [PhotoItem], options: UploadOptions) {
        guard uploadTask == nil, !targets.isEmpty else { return }
        // The similarity check changes which photos are included, so it can't run alongside an upload.
        stopFindingSimilar()
        lastUploadTVID = options.tvID
        uploadTask = Task {
            summary = await runUpload(targets: targets, options: options)
            uploadTask = nil
        }
    }

    func cancelUpload() {
        uploadTask?.cancel()
        statusText = "Stopping…"
    }

    /// A photo made ready for the TV, or found to be on it already.
    private enum PreparedPhoto {
        case alreadyOnTV(UploadRecord)
        case ready(fingerprint: String, sourceFingerprint: String, jpeg: Data)
    }

    private func prepare(_ item: PhotoItem, host: String, options: UploadOptions, onTV: Set<String>) async throws -> PreparedPhoto {
        let skipDuplicates = options.skipDuplicates
        // A refresh already knows the photos it sent before, without downloading them again.
        if case .source = options.owner, skipDuplicates, let key = item.origin.stableKey,
           let existing = registry.record(for: host, stableKey: key), onTV.contains(existing.contentID) {
            return .alreadyOnTV(existing)
        }

        let clock = ContinuousClock()
        let started = clock.now
        let data = try await PhotoLoader.data(for: item.origin)
        // Utility, not user-initiated: ImageIO decodes on its own default-QoS threads, and a
        // higher-priority thread waiting on them is a priority inversion.
        let sourceFingerprint = await Task.detached(priority: .utility) {
            PhotoLoader.fingerprint(of: data)
        }.value
        let adjustment = item.adjustment
        // A re-cropped photo is a different picture on the TV, so it gets its own fingerprint.
        let fingerprint = adjustment.isDefault ? sourceFingerprint : "\(sourceFingerprint)|\(adjustment.key)"

        if skipDuplicates, let existing = registry.record(for: host, fingerprint: fingerprint), onTV.contains(existing.contentID) {
            return .alreadyOnTV(existing)
        }

        let jpeg = try await Task.detached(priority: .utility) {
            try PhotoProcessor.shared.makeTVImage(from: data, adjustment: adjustment).jpeg
        }.value
        let original = data.count / 1024
        let optimized = jpeg.count / 1024
        let elapsed = clock.now - started
        log.info("Prepared \(item.name, privacy: .public): \(original) KB → \(optimized) KB in \(elapsed.description, privacy: .public)")
        return .ready(fingerprint: fingerprint, sourceFingerprint: sourceFingerprint, jpeg: jpeg)
    }

    /// Connects to the saved TV. If it doesn't answer at its saved address (routers often hand out a
    /// new one), finds it on the network and switches to it, keeping the pairing and history.
    private func connectToTV(_ tvID: UUID) async throws -> (client: FrameArtClient, host: String) {
        try await TVLocator.connect(tvID: tvID) { [weak self] text in self?.statusText = text }
    }

    private func runUpload(targets: [PhotoItem], options: UploadOptions) async -> UploadSummary {
        isWorking = true
        progress = 0
        defer { isWorking = false }

        let clock = ContinuousClock()
        let started = clock.now
        for item in targets { setStatus(item.id, .waiting) }

        var summary = UploadSummary()
        var client: FrameArtClient?
        var nextPhoto: Task<PreparedPhoto, Error>?
        var bytesSent = 0

        do {
            statusText = "Connecting to \(tvStore.label(for: options.tvID))… The first time, select Allow on the TV with your remote."
            let (firstConnection, host) = try await connectToTV(options.tvID)
            // Upload history is filed under the TV, not its address.
            let tvKey = options.tvKey
            var connected = firstConnection
            client = connected

            statusText = "Checking what's already on the TV…"
            var onTV = Set(try await connected.contentIDs())
            registry.prune(host: tvKey, keepingOnly: onTV)

            // Everything in this batch, whether uploaded now or already there.
            var batchIDs: [String] = []
            var supersededIDs: [String] = []
            var matteID = options.matteID
            var reconnectsLeft = 5

            /// Opens a fresh connection after the TV dropped the old one (it dozes off or restarts its art app).
            func reconnect(after error: Error) async throws {
                guard reconnectsLeft > 0 else { throw error }
                reconnectsLeft -= 1
                log.error("Reconnecting after: \(error.localizedDescription, privacy: .public)")
                let previousStatus = statusText
                statusText = "Lost the connection to the TV. Reconnecting…"
                await connected.disconnect()
                connected = try await FrameArtClient.connected(to: host, tvID: options.tvID)
                client = connected
                summary.reconnects += 1
                statusText = previousStatus
            }

            /// Runs a TV command, reconnecting and trying once more if the connection dropped.
            func withReconnect<T>(_ operation: (FrameArtClient) async throws -> T) async throws -> T {
                do {
                    return try await operation(connected)
                } catch let error as FrameTVError where error.isConnectionDrop {
                    try await reconnect(after: error)
                    return try await operation(connected)
                }
            }

            /// Uploads one photo and returns its content ID on the TV.
            func send(_ jpeg: Data) async throws -> String {
                do {
                    return try await withReconnect { try await $0.upload(jpeg: jpeg, matteID: matteID) }
                } catch FrameTVError.uploadNotConfirmed {
                    // Start a fresh session so a late confirmation can't be credited to the next photo,
                    // then check whether the TV saved the photo without saying so.
                    try await reconnect(after: FrameTVError.uploadNotConfirmed)
                    let newOnTV = Set(try await connected.contentIDs()).subtracting(onTV)
                    if newOnTV.count == 1, let contentID = newOnTV.first {
                        log.info("Upload confirmed late via the content list")
                        return contentID
                    }
                    throw FrameTVError.uploadNotConfirmed
                } catch FrameTVError.tvError("send_image", let code) where matteID != "none" {
                    // Maybe the mat is the problem. If the photo also fails without one, report that error.
                    let rejected = matteID
                    let contentID = try await withReconnect { try await $0.upload(jpeg: jpeg, matteID: "none") }
                    matteID = "none"
                    summary.notes.append("The TV didn't accept the mat “\(Matte.displayName(rejected))” (Samsung error \(code)), so photos were uploaded without a mat.")
                    return contentID
                }
            }

            func startPreparing(_ index: Int) -> Task<PreparedPhoto, Error>? {
                guard index < targets.count else { return nil }
                let item = targets[index]
                let snapshot = onTV
                setStatus(item.id, .preparing)
                return Task {
                    try await self.prepare(item, host: tvKey, options: options, onTV: snapshot)
                }
            }

            nextPhoto = startPreparing(0)
            for (index, item) in targets.enumerated() {
                try Task.checkCancellation()
                progress = Double(index) / Double(targets.count)
                let prefix = options.label.map { "\($0): photo" } ?? "Photo"
                statusText = "\(prefix) \(index + 1) of \(targets.count): \(item.name)"

                guard let current = nextPhoto else { break }
                // Resize the next photo while this one is on its way to the TV.
                nextPhoto = startPreparing(index + 1)

                do {
                    var prepared = try await withTaskCancellationHandler {
                        try await current.value
                    } onCancel: {
                        current.cancel()
                    }

                    // The same photo twice in one batch is only recognizable once the first has uploaded.
                    if case .ready(let fingerprint, _, _) = prepared, options.skipDuplicates,
                       let existing = registry.record(for: tvKey, fingerprint: fingerprint),
                       onTV.contains(existing.contentID) {
                        prepared = .alreadyOnTV(existing)
                    }

                    switch prepared {
                    case .alreadyOnTV(let existing):
                        if existing.matteID != matteID {
                            let mat = matteID
                            try await withReconnect { try await $0.changeMatte(contentID: existing.contentID, matteID: mat) }
                            registry.updateMatte(contentID: existing.contentID, matteID: matteID, for: tvKey)
                        }
                        registry.claim(contentID: existing.contentID, by: options.owner, stableKey: item.origin.stableKey, for: tvKey)
                        batchIDs.append(existing.contentID)
                        summary.alreadyOnTV += 1
                        setStatus(item.id, .alreadyOnTV)

                    case .ready(let fingerprint, let sourceFingerprint, let jpeg):
                        setStatus(item.id, .uploading)
                        let contentID = try await send(jpeg)
                        bytesSent += jpeg.count

                        // An earlier version of this photo (e.g. the old crop) is replaced by this one, unless
                        // another album or a manual upload still wants that version.
                        supersededIDs += registry
                            .otherVersions(for: tvKey, sourceFingerprint: sourceFingerprint, excluding: fingerprint)
                            .filter { $0.isOwned(by: options.owner) && $0.ownerCount == 1 }
                            .map(\.contentID)
                        var record = UploadRecord(
                            contentID: contentID,
                            fingerprint: fingerprint,
                            sourceFingerprint: sourceFingerprint,
                            matteID: matteID,
                            sourceName: item.name,
                            uploadedAt: Date(),
                            stableKey: item.origin.stableKey,
                            isManual: false
                        )
                        record.addOwner(options.owner)
                        registry.add(record, for: tvKey)
                        onTV.insert(contentID)
                        batchIDs.append(contentID)
                        summary.uploaded += 1
                        setStatus(item.id, .uploaded)
                    }
                } catch let error as FrameTVError where error.isConnectionFatal {
                    // Reconnecting already failed; the photos left are marked once the batch winds down.
                    throw error
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    log.error("\(item.name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                    summary.failures.append((item.name, error.localizedDescription))
                    setStatus(item.id, .failed(error.localizedDescription))
                }
            }
            progress = 1

            let replacedVersions = supersededIDs.filter { onTV.contains($0) && !batchIDs.contains($0) }
            if !replacedVersions.isEmpty, !options.replacePrevious {
                statusText = "Replacing earlier versions of re-cropped photos…"
                try await withReconnect { try await $0.delete(contentIDs: replacedVersions) }
                registry.remove(contentIDs: replacedVersions, for: tvKey)
                onTV.subtract(replacedVersions)
                summary.notes.append("Replaced \(replacedVersions.count) earlier version\(replacedVersions.count == 1 ? "" : "s") of photos you re-cropped.")
            }

            // Only after a batch that put something on the TV, so a failed read can never empty it.
            // Photos that another album or a manual upload still wants stay on the TV.
            if options.replacePrevious, !batchIDs.isEmpty {
                let plan = registry.releasePlan(for: options.owner, keeping: Set(batchIDs), host: tvKey)
                let previous = plan.delete.filter { onTV.contains($0) }
                if !previous.isEmpty {
                    let what = options.isRefresh ? "that left the album" : "from your previous upload"
                    statusText = "Removing \(previous.count) photo\(previous.count == 1 ? "" : "s") \(what)…"
                    try await withReconnect { try await $0.delete(contentIDs: previous) }
                    summary.removed = previous.count
                    onTV.subtract(previous)
                }
                registry.release(plan.release, from: options.owner, host: tvKey)
            }

            // Keep the local index of what's on this TV current, for browsing it from elsewhere.
            TVPhotoIndex.shared.update(tvID: options.tvID, contentIDsOnTV: onTV)

            let changedTV = summary.uploaded > 0 || summary.removed > 0
            if !batchIDs.isEmpty, !options.isRefresh || changedTV {
                statusText = "Updating Art Mode…"
                if options.slideshowEnabled {
                    do {
                        try await connected.setSlideshow(minutes: options.slideshowMinutes, shuffle: options.slideshowShuffle)
                        let order = options.slideshowShuffle ? "shuffled" : "in order"
                        summary.slideshowMessage = "Slideshow is on: My Photos changes \(SlideshowInterval.label(for: options.slideshowMinutes)), \(order)."
                    } catch {
                        summary.notes.append("Couldn't start the slideshow: \(error.localizedDescription)")
                    }
                } else if !options.isRefresh {
                    try? await connected.selectImage(contentID: batchIDs[0])
                }
            }
        } catch is CancellationError {
            summary.cancelled = true
        } catch {
            log.error("Upload stopped: \(String(describing: error), privacy: .public) (\(error.localizedDescription, privacy: .public))")
            summary.stopReason = error.localizedDescription
            summary.tvUnreachable = Self.meansTVUnreachable(error)
        }

        nextPhoto?.cancel()
        await client?.disconnect()
        // Photos the batch never got to: say why instead of quietly resetting them.
        for item in targets {
            guard let current = items.first(where: { $0.id == item.id }),
                  [.waiting, .preparing, .uploading].contains(current.status)
            else {
                continue
            }
            if let stopReason = summary.stopReason {
                summary.failures.append((item.name, "Not sent because the upload stopped."))
                setStatus(item.id, .failed(summary.tvUnreachable
                    ? "Not sent: couldn't reach the Frame."
                    : "Not sent because the upload stopped: \(stopReason)"))
            } else {
                setStatus(item.id, .pending)
            }
        }
        summary.bytesSent = bytesSent
        summary.elapsed = clock.now - started
        log.info("Batch finished: \(summary.uploaded) uploaded, \(summary.alreadyOnTV) skipped, \(summary.failed) failed, \(bytesSent / 1024) KB in \(summary.elapsed.description, privacy: .public)")
        statusText = summary.title
        return summary
    }

    /// The TV couldn't be found or stopped answering, as opposed to refusing something or a setting
    /// (Local Network permission, several TVs) that has its own fix to show.
    private static func meansTVUnreachable(_ error: Error) -> Bool {
        if let error = error as? FrameTVError {
            switch error {
            case .tvNotFound, .connectionLost, .notConnected, .timeout: return true
            default: return false
            }
        }
        return error is URLError || error is NWError
    }

    private func setStatus(_ id: PhotoItem.ID, _ status: UploadStatus) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].status = status
    }
}
