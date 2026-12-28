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
        if cancelled { return String(localized: "Stopped before it finished.") }
        if tvUnreachable { return String(localized: "Couldn't reach the Frame. Check that it's on and connected to the network.") }
        if let stopReason { return stopReason }
        var parts: [String] = []
        if uploaded > 0 { parts.append(String(localized: "\(uploaded) new")) }
        if removed > 0 { parts.append(String(localized: "\(removed) removed")) }
        if alreadyOnTV > 0 { parts.append(String(localized: "\(alreadyOnTV) unchanged")) }
        if failed > 0 { parts.append(String(localized: "\(failed) failed")) }
        return parts.isEmpty ? String(localized: "Nothing to change.") : parts.joined(separator: ", ") + "."
    }

    var title: String {
        if let titleOverride { return titleOverride }
        if cancelled { return String(localized: "Upload cancelled") }
        if tvUnreachable { return String(localized: "Couldn't reach your Frame") }
        if stopReason != nil { return String(localized: "Upload stopped") }
        if failed > 0 { return String(localized: "Upload finished with problems") }
        return String(localized: "Upload complete")
    }

    var message: String {
        if tvUnreachable { return unreachableMessage }
        var lines: [String] = []
        if let stopReason { lines.append(stopReason) }
        if uploaded > 0 { lines.append(String(localized: "Uploaded \(uploaded) photos.")) }
        if alreadyOnTV > 0 { lines.append(String(localized: "\(alreadyOnTV) already on the TV, so skipped.")) }
        if failed > 0 {
            lines.append(String(localized: "\(failed) photos didn't upload:"))
            let shown = 8
            for failure in failures.prefix(shown) {
                lines.append("• \(failure.name): \(failure.reason)")
            }
            if failures.count > shown {
                lines.append(String(localized: "• …and \(failures.count - shown) more. Each one is marked in the window with its reason."))
            }
        }
        if uploaded > 0 {
            func decimals(_ value: Double, _ places: Int) -> String { value.formatted(.number.precision(.fractionLength(places))) }
            let megabytes = Double(bytesSent) / 1_000_000
            let seconds = Double(elapsed.components.seconds)
            let perPhoto = seconds / Double(uploaded + alreadyOnTV)
            lines.append(String(localized: "Sent \(decimals(megabytes, 1)) MB in \(decimals(seconds, 0)) s (about \(decimals(perPhoto, 1)) s per photo)."))
        }
        if removed > 0 { lines.append(String(localized: "Removed \(removed) photos from earlier uploads.")) }
        if let slideshowMessage { lines.append(slideshowMessage) }
        if reconnects > 0 {
            lines.append(String(localized: "The connection to the TV dropped and was restored \(reconnects) times."))
        }
        lines += notes
        if lines.isEmpty { lines.append(String(localized: "Nothing was uploaded.")) }
        return lines.joined(separator: "\n")
    }

    /// Short and non-technical: how many photos didn't make it, and what to check.
    private var unreachableMessage: String {
        let outcome: String
        switch (uploaded, failed) {
        case (0, 0): outcome = String(localized: "Your photos weren't uploaded.")
        case (0, _): outcome = String(localized: "Failed to upload \(failed) photos.")
        default: outcome = String(localized: "Uploaded \(uploaded) photos, but failed to upload \(failed).")
        }
        return outcome + "\n\n" + String(localized: """
        Please check that your Frame is turned on and connected to the same network as this Mac, then try again.

        Tip: if the Frame drops off the network in Art Mode, turn on “Power On with Mobile” in the TV's Settings › All Settings › Connection › Network › Expert Settings (on 2021 and older Frames: Settings › General › Network › Expert Settings).
        """)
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
            ? String(localized: "Choose Photos from “\(urls[0].lastPathComponent)”")
            : String(localized: "Choose Photos from \(urls.count) Folders")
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
        pendingSelection = PendingSelection(title: String(localized: "Choose Photos from Your Albums")) { [weak self] in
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
            statusText = String(localized: "\(items.count) photos ready.")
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
                statusText = String(localized: "Couldn't mix in art: \(error.localizedDescription)")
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
            var item = work.photoItem(group: String(localized: "Mixed in · \(work.institution)"))
            guard !knownOrigins.contains(item.origin) else { continue }
            knownOrigins.insert(item.origin)
            item.adjustment = adjustments.adjustment(for: item.origin)
            items.insert(item, at: Int.random(in: 0...items.count))
            mixedInArt.insert(item.id)
            added += 1
        }
        guard added > 0 else { return }
        statusText = String(localized: "Mixed in \(added) public domain works.")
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
            statusText = String(localized: "Looking for similar photos… \(done) of \(total)")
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
        statusText = String(localized: "\(items.count) photos ready.")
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
                ? String(localized: "No similar photos found.")
                : String(localized: "Found \(flagged) photos that look like others (\(sets) sets); skipping unless you choose otherwise.")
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
            title: String(localized: "Choose Photos from “\(source.title)”"),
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
        clearingNote: String? = nil,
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
                let outcome = await clearForDay(source, note: clearingNote)
                results.append((source.title, outcome))
                removedForDay += outcome.removed
                if outcome.didNotFinish { allSucceeded = false }
            }
            if let slideshow, !Task.isCancelled, slideshow.isNewDay || removedForDay > 0 {
                if let problem = await startDaySlideshow(shuffle: slideshow.shuffle, tvID: tvID) {
                    var note = UploadSummary()
                    note.stopReason = problem
                    results.append((String(localized: "Slideshow"), note))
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
    private func clearForDay(_ source: PhotoSource, note: String? = nil) async -> UploadSummary {
        var summary = UploadSummary()
        let days = DaySchedule.describe(source.days ?? DaySchedule.allDays)
        do {
            summary.removed = try await removeAlbumPhotos(of: source)
            let what = summary.removed == 0 ? "" : " " + String(localized: "Removed \(summary.removed) photos.")
            let why = note ?? String(localized: "Not on the TV today (shown: \(days)).")
            sourceStore.recordRefresh(source.id, title: nil, photoCount: nil, result: "\(why)\(what)", failed: false)
        } catch {
            summary.stopReason = String(localized: "Couldn't take it off the TV for today: \(error.localizedDescription)")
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
        statusText = String(localized: "Connecting to \(tvStore.label(for: tvID))…")
        let (connected, _) = try await connectToTV(tvID)
        do {
            let onTV = Set(try await connected.contentIDs())
            let plan = registry.releasePlan(for: owner, keeping: [], host: tvKey)
            let toDelete = plan.delete.filter { onTV.contains($0) }
            if !toDelete.isEmpty {
                statusText = String(localized: "Removing \(toDelete.count) photos from “\(source.title)”…")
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

    /// Puts a TV's saved slideshow settings into effect now, without uploading anything (a hub was asked to).
    /// Returns a problem, if any.
    func applySlideshow(tvID: UUID) async -> String? {
        guard !isBusy else { return String(localized: "The hub is busy with this TV. It will try again in a few minutes.") }
        guard let tv = tvStore.tv(tvID) else { return String(localized: "This TV was removed on the hub.") }
        let options = UploadOptions.current(for: tv)
        isWorking = true
        defer {
            isWorking = false
            statusText = ""
        }
        do {
            let (connected, _) = try await connectToTV(tvID)
            do {
                try await connected.setSlideshow(minutes: options.slideshowEnabled ? options.slideshowMinutes : 0, shuffle: options.slideshowShuffle)
                await connected.disconnect()
            } catch {
                await connected.disconnect()
                throw error
            }
        } catch {
            return String(localized: "Couldn't change the slideshow: \(error.localizedDescription)")
        }
        // A title card still waiting for the guest stays up.
        await HostTitleCard.shared.repin(tv)
        return nil
    }

    /// Plays the day's photos: turns the slideshow on, shuffled or in order. Returns a problem, if any.
    private func startDaySlideshow(shuffle: Bool, tvID: UUID) async -> String? {
        guard let tv = tvStore.tv(tvID) else { return nil }
        isWorking = true
        defer { isWorking = false }
        let minutes = UploadOptions.current(for: tv).slideshowMinutes
        do {
            statusText = String(localized: "Updating Art Mode…")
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
            return String(localized: "Couldn't start today's slideshow: \(error.localizedDescription)")
        }
    }

    private func refreshOne(_ source: PhotoSource, slideshow: DaySlideshow? = nil) async -> UploadSummary {
        statusText = String(localized: "Reading “\(source.title)” from \(source.serviceName)…")
        let snapshot: SourceStore.Snapshot
        do {
            snapshot = try await SourceStore.currentPhotos(of: source)
        } catch {
            var summary = UploadSummary()
            summary.stopReason = String(localized: "Couldn't read the album: \(error.localizedDescription)")
            sourceStore.recordRefresh(source.id, title: nil, photoCount: nil, result: summary.stopReason!, failed: true)
            return summary
        }
        // (Pictures sent to a hub are the exception: there, an empty list means they were all taken back.)
        guard !snapshot.items.isEmpty || source.kind == .sentRemotely else {
            // Leave the TV alone: an empty read is more likely a hiccup than an emptied album.
            var summary = UploadSummary()
            summary.notes.append(String(localized: "The album has no photos right now, so nothing on the TV was changed."))
            sourceStore.recordRefresh(source.id, title: snapshot.title, photoCount: 0, result: String(localized: "The album is empty; nothing changed."), failed: false)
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
                summary.stopReason = String(localized: "Couldn't update the TV: \(error.localizedDescription)")
            }
            let emptied = snapshot.items.isEmpty ? String(localized: "None sent right now, so none are on the TV.") : String(localized: "Every photo is unticked, so none are on the TV.")
            let result = summary.stopReason ?? emptied
            sourceStore.recordRefresh(source.id, title: snapshot.title, photoCount: snapshot.items.count, result: result, failed: summary.stopReason != nil)
            return summary
        }

        guard let tv = tvStore.tv(source.tvID) else {
            var summary = UploadSummary()
            summary.stopReason = String(localized: "This album's TV has been removed.")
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
            if let title = results.first?.title { single.titleOverride = String(localized: "Refreshed “\(title)”") }
            if single.tvUnreachable { single.titleOverride = nil } else if single.didNotFinish { single.titleOverride = String(localized: "Refresh stopped") }
            return single
        }
        var combined = UploadSummary()
        combined.titleOverride = results.contains { $0.summary.didNotFinish || $0.summary.failed > 0 }
            ? String(localized: "Refresh finished with problems") : String(localized: "Refresh complete")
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
        guard uploadTask == nil else { return String(localized: "Wait for the current upload to finish, then try again.") }
        do {
            let removed = try await removeAlbumPhotos(of: source)
            sourceStore.remove(source.id)
            statusText = removed == 0 ? String(localized: "Disconnected “\(source.title)”.") : String(localized: "Disconnected “\(source.title)” and removed \(removed) photos from the TV.")
            return nil
        } catch {
            statusText = ""
            return String(localized: "Couldn't remove the photos from the TV, so the album is still connected: \(error.localizedDescription)")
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
        statusText = String(localized: "Stopping…")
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
            statusText = String(localized: "Connecting to \(tvStore.label(for: options.tvID))… The first time, select Allow on the TV with your remote.")
            let (firstConnection, host) = try await connectToTV(options.tvID)
            // Upload history is filed under the TV, not its address.
            let tvKey = options.tvKey
            var connected = firstConnection
            client = connected

            statusText = String(localized: "Checking what's already on the TV…")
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
                statusText = String(localized: "Lost the connection to the TV. Reconnecting…")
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
                    summary.notes.append(String(localized: "The TV didn't accept the mat “\(Matte.displayName(rejected))” (Samsung error \(code)), so photos were uploaded without a mat."))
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
                let position = String(localized: "Photo \(index + 1) of \(targets.count): \(item.name)")
                statusText = options.label.map { "\($0): \(position)" } ?? position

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
                statusText = String(localized: "Replacing earlier versions of re-cropped photos…")
                try await withReconnect { try await $0.delete(contentIDs: replacedVersions) }
                registry.remove(contentIDs: replacedVersions, for: tvKey)
                onTV.subtract(replacedVersions)
                summary.notes.append(String(localized: "Replaced \(replacedVersions.count) earlier versions of photos you re-cropped."))
            }

            // Only after a batch that put something on the TV, so a failed read can never empty it.
            // Photos that another album or a manual upload still wants stay on the TV.
            if options.replacePrevious, !batchIDs.isEmpty {
                let plan = registry.releasePlan(for: options.owner, keeping: Set(batchIDs), host: tvKey)
                let previous = plan.delete.filter { onTV.contains($0) }
                if !previous.isEmpty {
                    statusText = options.isRefresh
                        ? String(localized: "Removing \(previous.count) photos that left the album…")
                        : String(localized: "Removing \(previous.count) photos from your previous upload…")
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
                statusText = String(localized: "Updating Art Mode…")
                if options.slideshowEnabled {
                    do {
                        try await connected.setSlideshow(minutes: options.slideshowMinutes, shuffle: options.slideshowShuffle)
                        let interval = SlideshowInterval.label(for: options.slideshowMinutes)
                        summary.slideshowMessage = options.slideshowShuffle
                            ? String(localized: "Slideshow is on: My Photos changes \(interval), shuffled.")
                            : String(localized: "Slideshow is on: My Photos changes \(interval), in order.")
                    } catch {
                        summary.notes.append(String(localized: "Couldn't start the slideshow: \(error.localizedDescription)"))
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
                summary.failures.append((item.name, String(localized: "Not sent because the upload stopped.")))
                setStatus(item.id, .failed(summary.tvUnreachable
                    ? String(localized: "Not sent: couldn't reach the Frame.")
                    : String(localized: "Not sent because the upload stopped: \(stopReason)")))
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

// MARK: - Other frames

/// What a "Send to Frames" run does.
struct DisplaySendOptions {
    var displayIDs: [UUID]
    /// Don't send a photo a frame already got (same photo, same crop, same frame settings).
    var skipDuplicates = true
    /// Remove photos this app sent to the frame before that aren't in this batch (frames that allow it).
    var replacePrevious = false
}

extension UploadCoordinator {
    /// Sends the ticked photos to other frames (Fraimic, Meural, Google Photos album, email, folder),
    /// each drawn for that frame's own screen. The Samsung TV upload is unchanged.
    func sendToDisplays(_ options: DisplaySendOptions) {
        let photos = items.filter(\.isIncluded)
        guard uploadTask == nil, !photos.isEmpty, !options.displayIDs.isEmpty else { return }
        stopFindingSimilar()
        uploadTask = Task {
            summary = await runDisplaySend(photos: photos, options: options)
            uploadTask = nil
        }
    }

    private func runDisplaySend(photos: [PhotoItem], options: DisplaySendOptions) async -> UploadSummary {
        isWorking = true
        progress = 0
        defer { isWorking = false }

        let store = DisplayStore.shared
        let clock = ContinuousClock()
        let started = clock.now
        let displays = options.displayIDs.compactMap { store.display($0) }
        var summary = UploadSummary()
        summary.titleOverride = displays.count == 1 ? String(localized: "Sent to \(displays[0].name)") : String(localized: "Sent to \(displays.count) frames")
        var bytesSent = 0
        var stepsDone = 0
        let steps = max(displays.count * photos.count, 1)
        for photo in photos { setStatus(photo.id, .waiting) }

        do {
            for listed in displays {
                try Task.checkCancellation()
                // A Fraimic says which canvas it is, so the pictures fit its panel (13.3" or 31.5").
                let display = listed.kind == .fraimic ? (await store.refreshFraimicModel(listed.id) ?? listed) : listed
                let target = store.makeTarget(for: display)
                let spec = target.renderSpec
                statusText = String(localized: "Getting \(display.name) ready…")
                do {
                    try await target.prepare()
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    summary.notes.append(String(localized: "\(display.name): nothing sent. \(error.localizedDescription)"))
                    stepsDone += photos.count
                    continue
                }
                if target.capabilities.contains(.list), let present = try? await target.list() {
                    store.prune(display.id, keeping: Set(present.map(\.id)))
                }

                var sent = 0
                var already = 0
                var removed = 0
                var keepIDs: Set<String> = []
                var firstNewID: String?
                var batch: [(image: RenderedImage, name: String, fingerprint: String, photoID: PhotoItem.ID)] = []
                // Email goes in as few messages as possible; Google takes batches; the rest one by one.
                let batchSize = display.kind == .email ? Int.max : (display.kind == .googlePhotosAlbum ? 10 : 1)

                func flush() async throws {
                    guard !batch.isEmpty else { return }
                    let pending = batch
                    batch.removeAll()
                    for entry in pending { setStatus(entry.photoID, .uploading) }
                    do {
                        let ids = try await target.sendBatch(pending.map { (image: $0.image, name: $0.name) })
                        var records: [DisplaySendRecord] = []
                        for (entry, remoteID) in zip(pending, ids) {
                            records.append(DisplaySendRecord(remoteID: remoteID, fingerprint: entry.fingerprint, name: entry.name, sentAt: Date()))
                            keepIDs.insert(remoteID)
                            if firstNewID == nil { firstNewID = remoteID }
                            bytesSent += entry.image.payload.count
                            sent += 1
                            setStatus(entry.photoID, .uploaded)
                        }
                        store.addRecords(records, for: display.id)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        for entry in pending {
                            summary.failures.append((entry.name, "\(display.name): \(error.localizedDescription)"))
                            setStatus(entry.photoID, .failed(error.localizedDescription))
                        }
                    }
                }

                for (index, photo) in photos.enumerated() {
                    try Task.checkCancellation()
                    stepsDone += 1
                    progress = Double(stepsDone) / Double(steps)
                    statusText = "\(display.name): \(String(localized: "Photo \(index + 1) of \(photos.count): \(photo.name)"))"
                    setStatus(photo.id, .preparing)
                    do {
                        let adjustment = photo.adjustment
                        // Album photos are known by their album key, so a scheduled refresh can skip
                        // ones a frame already has without downloading them again.
                        let keyFingerprint = photo.origin.stableKey.map { "\($0)|\(adjustment.key)|\(spec.key)" }
                        if options.skipDuplicates, let keyFingerprint,
                           let existing = store.record(for: display.id, fingerprint: keyFingerprint) {
                            keepIDs.insert(existing.remoteID)
                            already += 1
                            setStatus(photo.id, .alreadyOnTV)
                            continue
                        }
                        let data = try await PhotoLoader.data(for: photo.origin)
                        let fingerprint: String
                        if let keyFingerprint {
                            fingerprint = keyFingerprint
                        } else {
                            let sourceFingerprint = await Task.detached(priority: .utility) {
                                PhotoLoader.fingerprint(of: data)
                            }.value
                            fingerprint = "\(sourceFingerprint)|\(adjustment.key)|\(spec.key)"
                        }
                        if options.skipDuplicates, let existing = store.record(for: display.id, fingerprint: fingerprint) {
                            keepIDs.insert(existing.remoteID)
                            already += 1
                            setStatus(photo.id, .alreadyOnTV)
                            continue
                        }
                        let rendered = try await Task.detached(priority: .utility) {
                            try PhotoProcessor.shared.makeImage(from: data, spec: spec, adjustment: adjustment)
                        }.value
                        batch.append((rendered, photo.name, fingerprint, photo.id))
                        if batch.count >= batchSize { try await flush() }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        summary.failures.append((photo.name, "\(display.name): \(error.localizedDescription)"))
                        setStatus(photo.id, .failed(error.localizedDescription))
                    }
                }
                try await flush()

                // Only after a batch that sent or kept something, so a failed run can never empty a frame.
                if options.replacePrevious, target.capabilities.contains(.delete), !keepIDs.isEmpty {
                    let previous = store.records(for: display.id).map(\.remoteID).filter { !keepIDs.contains($0) }
                    if !previous.isEmpty {
                        statusText = String(localized: "Removing \(previous.count) earlier photos from \(display.name)…")
                        do {
                            try await target.remove(previous)
                            store.removeRecords(remoteIDs: Set(previous), for: display.id)
                            removed = previous.count
                        } catch {
                            summary.notes.append(String(localized: "\(display.name): couldn't remove earlier photos. \(error.localizedDescription)"))
                        }
                    }
                }
                await target.finish()

                var parts = [String(localized: "\(sent) sent")]
                if already > 0 { parts.append(String(localized: "\(already) already there")) }
                if removed > 0 { parts.append(String(localized: "\(removed) removed")) }
                var line = "\(display.name): " + parts.joined(separator: ", ") + "."
                if target.capabilities.contains(.userFinishesSend), sent > 0 {
                    line += " " + String(localized: "Press Send in each new email to deliver them.")
                }
                if display.kind == .googlePhotosAlbum, sent > 0 {
                    line += " " + String(localized: "Frames following the album pick them up on their own; Aura can take a few minutes.")
                }
                summary.notes.append(line)

                // A Fraimic or Meural shows one picture: put the first new one up now.
                if target.capabilities.contains(.showsOneImage), let firstNewID {
                    statusText = String(localized: "Sending the first picture to \(display.name)…")
                    if await store.show(firstNewID, on: display.id) {
                        summary.notes.append(display.kind == .fraimic
                            ? String(localized: "\(display.name) is drawing the first picture now (about 30 seconds).")
                            : String(localized: "\(display.name) is showing the first picture now."))
                    } else {
                        summary.notes.append(store.statusLines[display.id] ?? String(localized: "\(display.name) didn't answer; the pictures are saved and will show when it wakes, if rotation is on."))
                    }
                }
            }
        } catch is CancellationError {
            summary.cancelled = true
        } catch {
            summary.stopReason = error.localizedDescription
        }

        for photo in photos {
            guard let current = items.first(where: { $0.id == photo.id }),
                  [.waiting, .preparing, .uploading].contains(current.status)
            else {
                continue
            }
            setStatus(photo.id, .pending)
        }
        summary.bytesSent = bytesSent
        summary.elapsed = clock.now - started
        statusText = summary.title
        return summary
    }

    /// Sends a TV's scheduled albums to the frames that follow its schedule (see
    /// `SavedDisplay.followsTVID`): today's albums, or the Guest showcase in Guest mode. Photos a frame
    /// already has are skipped, and photos from albums that are off today come off the frames that can
    /// delete. Returns false if a frame couldn't be reached or a photo failed.
    func feedFollowers(of tvID: UUID, sourceIDs: [UUID]) async -> Bool {
        let store = DisplayStore.shared
        let followers = store.followers(of: tvID)
        guard !followers.isEmpty, uploadTask == nil else { return true }

        var photos: [PhotoItem] = []
        var seen: Set<String> = []
        var readEverything = true
        for id in sourceIDs {
            guard let source = sourceStore.source(id) else { continue }
            statusText = String(localized: "Reading “\(source.title)” for other frames…")
            guard let snapshot = try? await SourceStore.currentPhotos(of: source) else {
                readEverything = false
                continue
            }
            let excluded = source.excludedKeys ?? []
            for item in snapshot.items {
                if let key = item.origin.stableKey {
                    guard !excluded.contains(key), seen.insert(key).inserted else { continue }
                }
                photos.append(item)
            }
        }
        // An empty read is more likely a hiccup than an emptied album: leave the frames alone.
        guard !photos.isEmpty else { return readEverything }

        let options = DisplaySendOptions(
            displayIDs: followers.map(\.id),
            skipDuplicates: true,
            // Only replace when every album was read, so a failed read never empties a frame.
            replacePrevious: readEverything
        )
        let result = await runDisplaySend(photos: photos, options: options)
        let time = Date().formatted(date: .omitted, time: .shortened)
        for display in followers {
            let prefix = "\(display.name): "
            var lines: [String] = result.notes.filter { $0.hasPrefix(prefix) }
            if let failure = result.failures.first(where: { $0.reason.hasPrefix(prefix) }) {
                let reason = String(failure.reason.dropFirst(prefix.count))
                lines.append(String(localized: "\(failure.name) failed: \(reason)"))
            }
            if !lines.isEmpty {
                store.statusLines[display.id] = String(localized: "Scheduled refresh at \(time).") + " " + lines.joined(separator: " ")
            }
        }
        return readEverything && !result.didNotFinish && result.failed == 0
    }
}
