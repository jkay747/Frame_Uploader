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
            if !albumTitles.isEmpty { return "From " + albumTitles.map { "“\($0)”" }.joined(separator: ", ") }
            if isManualUpload { return "Uploaded with Frame Uploader" }
            return "Added another way"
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

    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "tv-photos")
    private let registry = UploadRegistry.shared
    private let sourceStore = SourceStore.shared
    private var loadTask: Task<Void, Never>?

    var selectedPhotos: [Photo] { photos.filter { selection.contains($0.id) } }

    // MARK: - Loading

    /// Reads My Photos from the TV, then fetches previews it doesn't have yet.
    func reload() {
        guard phase == .idle else { return }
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

    private func load() async {
        statusText = "Connecting to your TV…"
        let client: FrameArtClient
        let host: String
        do {
            (client, host) = try await TVLocator.connect { [weak self] text in self?.statusText = text }
        } catch {
            fail(error)
            return
        }

        do {
            statusText = "Reading My Photos…"
            let artworks = try await client.artworks()
            photos = describe(artworks, host: host)
            selection.formIntersection(photos.map(\.id))
            let ids = Set(photos.map(\.id))
            thumbnails = thumbnails.filter { ids.contains($0.key) }
            hasLoaded = true
        } catch {
            await client.disconnect()
            fail(error)
            return
        }

        let missing = photos.map(\.id).filter { thumbnails[$0] == nil }
        var done = 0
        do {
            for start in stride(from: 0, to: missing.count, by: 12) {
                try Task.checkCancellation()
                statusText = "Loading previews… \(done) of \(missing.count)"
                let chunk = Array(missing[start..<min(start + 12, missing.count)])
                for (id, data) in try await client.thumbnails(contentIDs: chunk) {
                    if let image = NSImage(data: data) { thumbnails[id] = image }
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
            errorMessage = "Couldn't load every preview: \(error.localizedDescription)"
        }
        await client.disconnect()
    }

    private var summaryText: String {
        "\(photos.count) photo\(photos.count == 1 ? "" : "s") in My Photos on the TV."
    }

    private func describe(_ artworks: [TVArtwork], host: String) -> [Photo] {
        var records: [String: UploadRecord] = [:]
        for record in registry.records(for: host) { records[record.contentID] = record }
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
        let count = "\(targets.count) photo\(targets.count == 1 ? "" : "s")"
        statusText = "Connecting to your TV…"
        do {
            let (client, host) = try await TVLocator.connect { [weak self] text in self?.statusText = text }
            let remaining: Set<String>
            do {
                statusText = "Deleting \(count) from the TV…"
                try await client.delete(contentIDs: targets)
                remaining = Set(try await client.artworks().map(\.id))
                await client.disconnect()
            } catch {
                await client.disconnect()
                throw error
            }

            let deleted = targets.filter { !remaining.contains($0) }
            // Forget them, so the app doesn't think they're still on the TV.
            registry.remove(contentIDs: deleted, for: host)
            photos.removeAll { !remaining.contains($0.id) }
            for id in deleted { thumbnails[id] = nil }
            selection.subtract(deleted)

            statusText = "Deleted \(deleted.count) photo\(deleted.count == 1 ? "" : "s") from the TV. \(summaryText)"
            if deleted.count < targets.count {
                let kept = targets.count - deleted.count
                errorMessage = "The TV kept \(kept) of the photos you chose. Try deleting \(kept == 1 ? "it" : "them") again."
            }
        } catch {
            statusText = ""
            errorMessage = "Couldn't delete the photos: \(error.localizedDescription)"
        }
    }
}
