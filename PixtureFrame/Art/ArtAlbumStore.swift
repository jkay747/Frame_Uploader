import Foundation

/// A local album of public-domain works picked in the Public Domain Art window. It's connected like
/// a shared album, so it can be refreshed, previewed and given days in Connected Albums.
struct ArtAlbum: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var works: [ArtWork] = []
}

/// The art albums, saved in ~/Library/Application Support/FrameUploader/art-albums.json.
@MainActor
final class ArtAlbumStore: ObservableObject {
    static let shared = ArtAlbumStore()

    @Published private(set) var albums: [ArtAlbum] = []

    nonisolated private static let fileURL = AppSupport.directory.appendingPathComponent("art-albums.json")

    init() {
        albums = Self.readAll()
    }

    /// Makes a new album of the works and connects it, so it shows in Connected Albums.
    @discardableResult
    func createAlbum(named name: String, with works: [ArtWork]) -> ArtAlbum {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let album = ArtAlbum(name: trimmed.isEmpty ? String(localized: "Public Domain Art") : trimmed, works: unique(works))
        albums.append(album)
        save()
        SourceStore.shared.connect(.artAlbum(id: album.id), title: album.name)
        return album
    }

    /// Adds works to an album, skipping ones already in it. Returns how many were added.
    @discardableResult
    func add(_ works: [ArtWork], to albumID: UUID) -> Int {
        guard let index = albums.firstIndex(where: { $0.id == albumID }) else { return 0 }
        let known = Set(albums[index].works.map(\.id))
        let new = unique(works).filter { !known.contains($0.id) }
        albums[index].works += new
        save()
        // Make sure it's connected, in case it was disconnected.
        SourceStore.shared.connect(.artAlbum(id: albumID), title: albums[index].name)
        return new.count
    }

    func remove(_ workIDs: Set<String>, from albumID: UUID) {
        guard let index = albums.firstIndex(where: { $0.id == albumID }) else { return }
        albums[index].works.removeAll { workIDs.contains($0.id) }
        save()
    }

    func album(_ id: UUID) -> ArtAlbum? {
        albums.first { $0.id == id }
    }

    private func unique(_ works: [ArtWork]) -> [ArtWork] {
        var seen = Set<String>()
        return works.filter { seen.insert($0.id).inserted }
    }

    // MARK: - Saving

    /// Reads one album straight from disk, for refreshes that run off the main thread.
    nonisolated static func readAlbum(_ id: UUID) -> ArtAlbum? {
        readAll().first { $0.id == id }
    }

    nonisolated private static func readAll() -> [ArtAlbum] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        return (try? JSONDecoder().decode([ArtAlbum].self, from: data)) ?? []
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(albums) else { return }
        try? data.write(to: Self.fileURL, options: .atomic)
    }
}

extension ArtWork {
    /// This work as a photo in the upload list.
    func photoItem(sourceID: UUID? = nil, group: String? = nil) -> PhotoItem {
        var item = PhotoItem(
            origin: .art(self),
            name: displayName,
            group: group ?? institution,
            sourceID: sourceID
        )
        item.isIncluded = true
        return item
    }
}
