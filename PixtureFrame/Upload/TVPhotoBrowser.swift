import AppKit
import Foundation
import os

/// What's in My Photos on the TV, with previews, and deleting photos from it.
@MainActor
final class TVPhotoBrowser: ObservableObject {
    static let shared = TVPhotoBrowser()

    struct Photo: Identifiable, Hashable {
        let artwork: TVArtwork
        var id: String { artwork.id }
        /// The file or photo name, when this app uploaded it.
        var uploadedName: String?
        /// Connected albums that put this photo on the TV.
        var albumTitles: [String] = []
        /// Uploaded by hand with this app.
        var isManualUpload = false

        var isFromThisApp: Bool { uploadedName != nil }

        /// One line under the preview: where the photo came from.
        var origin: String {
            if !albumTitles.isEmpty { return String(localized: "From \(albumTitles.map { "“\($0)”" }.joined(separator: ", "))") }
            if isManualUpload { return String(localized: "Uploaded with PixtureFrame") }
            return String(localized: "Added another way")
        }
    }

    enum Phase: Equatable {
        case idle, loading, deleting
    }

    @Published private(set) var photos: [Photo] = []
    @Published private(set) var thumbnails: [String: NSImage] = [:]
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var hasLoaded = false
    @Published private(set) var statusText = ""
    @Published private(set) var errorMessage: String?
    @Published var selection: Set<String> = []
    /// The TV being shown. Changes when the window switches TVs.
    @Published private(set) var tvID: UUID?
    /// Set while showing the saved copy of the TV's list because the TV couldn't be reached.
    @Published private(set) var savedListDate: Date?

    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "tv-photos")
    private let registry = UploadRegistry.shared
    private let sourceStore = SourceStore.shared
    private let index = TVPhotoIndex.shared
    private var loadTask: Task<Void, Never>?
    /// When the saved list being shown was written, to notice that an upload or a background read changed it.
    private var shownVersion: Date?

    var selectedPhotos: [Photo] { photos.filter { selection.contains($0.id) } }

    // MARK: - Loading

    /// Reads My Photos from the TV, then fetches previews it doesn't have yet.
    func reload() {
        guard phase == .idle else { return }
        showSaved(for: TVStore.shared.activeTVID)
        phase = .loading
        errorMessage = nil
        loadTask = Task {
            await load()
            phase = .idle
            loadTask = nil
        }
    }

    func stopLoading() {
        loadTask?.cancel()
    }

    /// Shows the active TV's saved list without connecting, e.g. while an upload is running.
    func showSavedList() {
        showSaved(for: TVStore.shared.activeTVID)
    }

    /// Switching TVs, or the saved list changed: shows what was on the TV last time, until it answers.
    private func showSaved(for id: UUID) {
        let saved = index.snapshot(for: id)
        guard id != tvID || saved?.updatedAt != shownVersion else { return }
        if id != tvID {
            tvID = id
            thumbnails = [:]
        }
        selection = []
        photos = []
        hasLoaded = false
        savedListDate = nil
        shownVersion = saved?.updatedAt
        guard let saved else { return }
        photos = describe(saved.photos.map(\.artwork), tvID: id)
        for photo in photos where thumbnails[photo.id] == nil {
            if let image = index.thumbnail(photo.id, tvID: id) { thumbnails[photo.id] = image }
        }
        savedListDate = saved.updatedAt
        hasLoaded = true
    }

    private func load() async {
        guard let tvID else { return }
        let label = TVStore.shared.label(for: tvID)
        statusText = String(localized: "Connecting to \(label)…")
        let target = SamsungFrameTarget(tvID: tvID)
        do {
            try await target.prepare { [weak self] text in self?.statusText = text }
        } catch {
            fail(error)
            if let savedListDate, !photos.isEmpty {
                errorMessage = String(localized: "Couldn't reach \(label), so this is what was on it \(savedListDate.formatted(.relative(presentation: .named))). \(error.localizedDescription)")
            }
            return
        }

        do {
            statusText = String(localized: "Reading My Photos…")
            let artworks = try await target.artworks()
            index.replace(tvID: tvID, with: artworks)
            shownVersion = index.snapshot(for: tvID)?.updatedAt
            savedListDate = nil
            photos = describe(artworks, tvID: tvID)
            selection.formIntersection(photos.map(\.id))
            let ids = Set(photos.map(\.id))
            thumbnails = thumbnails.filter { ids.contains($0.key) }
            hasLoaded = true
        } catch {
            await target.finish()
            fail(error)
            return
        }

        // Previews saved earlier are already showing; only fetch the rest.
        let missing = photos.map(\.id).filter { thumbnails[$0] == nil }
        var done = 0
        do {
            for start in stride(from: 0, to: missing.count, by: 12) {
                try Task.checkCancellation()
                statusText = String(localized: "Loading previews… \(done) of \(missing.count)")
                let chunk = Array(missing[start..<min(start + 12, missing.count)])
                for (id, data) in try await target.previews(of: chunk) {
                    if let image = NSImage(data: data) {
                        thumbnails[id] = image
                        index.saveThumbnail(data, for: id, tvID: tvID)
                    }
                }
                done += chunk.count
            }
            statusText = summaryText
        } catch is CancellationError {
            statusText = summaryText
        } catch {
            // The list is still useful without pictures.
            log.error("Previews failed: \(error.localizedDescription, privacy: .public)")
            statusText = summaryText
            errorMessage = String(localized: "Couldn't load every preview: \(error.localizedDescription)")
        }
        await target.finish()
    }

    private var summaryText: String {
        String(localized: "\(photos.count) photos in My Photos on the TV.")
    }

    private func describe(_ artworks: [TVArtwork], tvID: UUID) -> [Photo] {
        var records: [String: UploadRecord] = [:]
        for record in registry.records(for: tvID.uuidString) { records[record.contentID] = record }
        return artworks.map { artwork in
            var photo = Photo(artwork: artwork)
            if let record = records[artwork.id] {
                photo.uploadedName = record.sourceName
                photo.isManualUpload = record.isManual
                photo.albumTitles = record.sourceIDs.compactMap { sourceStore.source($0)?.title }
            }
            return photo
        }
    }

    private func fail(_ error: Error) {
        if error is CancellationError { return }
        statusText = ""
        errorMessage = error.localizedDescription
    }

    // MARK: - Deleting

    /// Deletes photos from My Photos on the TV, then reads the list again to confirm they're gone.
    func delete(_ ids: Set<String>) async {
        guard !ids.isEmpty, phase != .deleting else { return }
        if let loadTask {
            loadTask.cancel()
            await loadTask.value
        }
        phase = .deleting
        errorMessage = nil
        defer { phase = .idle }

        let targets = photos.map(\.id).filter(ids.contains)
        guard let tvID else { return }
        statusText = String(localized: "Connecting to \(TVStore.shared.label(for: tvID))…")
        do {
            let target = SamsungFrameTarget(tvID: tvID)
            try await target.prepare { [weak self] text in self?.statusText = text }
            let remaining: Set<String>
            do {
                statusText = String(localized: "Deleting \(targets.count) photos from the TV…")
                try await target.remove(targets)
                let artworks = try await target.artworks()
                index.replace(tvID: tvID, with: artworks)
                shownVersion = index.snapshot(for: tvID)?.updatedAt
                remaining = Set(artworks.map(\.id))
                await target.finish()
            } catch {
                await target.finish()
                throw error
            }

            let deleted = targets.filter { !remaining.contains($0) }
            // Forget them, so the app doesn't think they're still on the TV.
            registry.remove(contentIDs: deleted, for: tvID.uuidString)
            photos.removeAll { !remaining.contains($0.id) }
            for id in deleted { thumbnails[id] = nil }
            selection.subtract(deleted)

            statusText = String(localized: "Deleted \(deleted.count) photos from the TV.") + " " + summaryText
            if deleted.count < targets.count {
                let kept = targets.count - deleted.count
                errorMessage = String(localized: "The TV kept \(kept) of the photos you chose. Try deleting again.")
            }
        } catch {
            statusText = ""
            errorMessage = String(localized: "Couldn't delete the photos: \(error.localizedDescription)")
        }
    }
}
