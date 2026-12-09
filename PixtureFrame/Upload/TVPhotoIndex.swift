import AppKit
import Foundation

/// A local copy of what's in My Photos on each TV, with previews, so a TV can be looked at when the
/// Mac is somewhere else (or the TV is asleep and off Wi-Fi).
///
/// Kept in ~/Library/Application Support/FrameUploader/TVs/<TV id>/: `photos.json` lists the TV's
/// photos as of the last time the app read them or changed them, and `thumbnails/` holds a JPEG
/// preview of each. Together with `tvs.json` (locations and TVs), each TV's settings store, its
/// connected albums in `sources.json` and its upload history in `uploads.json`, that's everything
/// the app knows about a TV.
@MainActor
final class TVPhotoIndex {
    static let shared = TVPhotoIndex()

    struct Entry: Codable, Hashable {
        var id: String
        var addedAt: Date?
        var width: Int?
        var height: Int?

        init(_ artwork: TVArtwork) {
            id = artwork.id
            addedAt = artwork.addedAt
            width = artwork.width
            height = artwork.height
        }

        init(id: String, addedAt: Date?) {
            self.id = id
            self.addedAt = addedAt
        }

        var artwork: TVArtwork { TVArtwork(id: id, addedAt: addedAt, width: width, height: height) }
    }

    struct Snapshot: Codable {
        var updatedAt: Date
        var photos: [Entry]
    }

    private let root = AppSupport.directory.appendingPathComponent("TVs", isDirectory: true)
    private var cache: [UUID: Snapshot] = [:]

    // MARK: - Reading

    func snapshot(for tvID: UUID) -> Snapshot? {
        if let cached = cache[tvID] { return cached }
        guard let data = try? Data(contentsOf: listURL(tvID)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let snapshot = try? decoder.decode(Snapshot.self, from: data)
        cache[tvID] = snapshot
        return snapshot
    }

    func thumbnail(_ contentID: String, tvID: UUID) -> NSImage? {
        NSImage(contentsOf: thumbnailURL(contentID, tvID: tvID))
    }

    // MARK: - Writing

    /// The TV's full list, just read from it. Previews of photos no longer there are deleted.
    func replace(tvID: UUID, with artworks: [TVArtwork]) {
        write(Snapshot(updatedAt: Date(), photos: artworks.map(Entry.init)), for: tvID)
        removeThumbnails(except: Set(artworks.map(\.id)), tvID: tvID)
    }

    /// After an upload: the content IDs on the TV now. Known photos keep their details.
    func update(tvID: UUID, contentIDsOnTV: Set<String>) {
        let known = snapshot(for: tvID)?.photos ?? []
        var photos = known.filter { contentIDsOnTV.contains($0.id) }
        let knownIDs = Set(known.map(\.id))
        let now = Date()
        photos += contentIDsOnTV.subtracting(knownIDs).sorted().map { Entry(id: $0, addedAt: now) }
        write(Snapshot(updatedAt: now, photos: photos), for: tvID)
        removeThumbnails(except: contentIDsOnTV, tvID: tvID)
    }

    /// After photos were deleted from the TV.
    func update(tvID: UUID, removing contentIDs: [String]) {
        guard !contentIDs.isEmpty, var snapshot = snapshot(for: tvID) else { return }
        let gone = Set(contentIDs)
        snapshot.photos.removeAll { gone.contains($0.id) }
        snapshot.updatedAt = Date()
        write(snapshot, for: tvID)
        for id in gone { try? FileManager.default.removeItem(at: thumbnailURL(id, tvID: tvID)) }
    }

    func saveThumbnail(_ data: Data, for contentID: String, tvID: UUID) {
        let url = thumbnailURL(contentID, tvID: tvID)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// When a TV is removed.
    func erase(tvID: UUID) {
        cache[tvID] = nil
        try? FileManager.default.removeItem(at: folder(tvID))
    }

    // MARK: - Files

    private func folder(_ tvID: UUID) -> URL {
        root.appendingPathComponent(tvID.uuidString, isDirectory: true)
    }

    private func listURL(_ tvID: UUID) -> URL {
        folder(tvID).appendingPathComponent("photos.json")
    }

    private func thumbnailURL(_ contentID: String, tvID: UUID) -> URL {
        // Content IDs look like "MY_F0012"; keep the file name safe whatever the TV sends.
        let safe = contentID.map { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" ? $0 : "_" }
        return folder(tvID).appendingPathComponent("thumbnails", isDirectory: true)
            .appendingPathComponent(String(safe) + ".jpg")
    }

    private func write(_ snapshot: Snapshot, for tvID: UUID) {
        cache[tvID] = snapshot
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: folder(tvID), withIntermediateDirectories: true)
        try? data.write(to: listURL(tvID), options: .atomic)
    }

    private func removeThumbnails(except keep: Set<String>, tvID: UUID) {
        let directory = folder(tvID).appendingPathComponent("thumbnails", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        let keepNames = Set(keep.map { thumbnailURL($0, tvID: tvID).lastPathComponent })
        for file in files where !keepNames.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
