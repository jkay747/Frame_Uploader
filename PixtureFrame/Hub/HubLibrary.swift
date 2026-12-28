import Foundation

/// The pictures sent to this hub's TVs from another Mac, kept in
/// ~/Library/Application Support/FrameUploader/Hub/<TV id>/: a JPEG each, and `sent.json` with their
/// names in order. Each TV shows its own as the connected album "Sent from my other Mac".
enum HubLibrary {
    struct Entry: Codable, Equatable {
        var id: UUID
        var name: String
    }

    enum Problem: LocalizedError {
        case unreadable

        var errorDescription: String? { String(localized: "The pictures sent from your other Mac couldn't be read on this Mac.") }
    }

    static func folder(_ tvID: UUID) -> URL {
        AppSupport.directory.appendingPathComponent("Hub/\(tvID.uuidString)", isDirectory: true)
    }

    static func fileURL(_ photoID: UUID, tvID: UUID) -> URL {
        folder(tvID).appendingPathComponent(photoID.uuidString + ".jpg")
    }

    private static func listURL(_ tvID: UUID) -> URL {
        folder(tvID).appendingPathComponent("sent.json")
    }

    /// Nil when nothing was ever sent, or the list can't be read.
    static func entries(_ tvID: UUID) -> [Entry]? {
        guard let data = try? Data(contentsOf: listURL(tvID)) else { return nil }
        return try? JSONDecoder().decode([Entry].self, from: data)
    }

    static func save(_ entries: [Entry], tvID: UUID) throws {
        try FileManager.default.createDirectory(at: folder(tvID), withIntermediateDirectories: true)
        try JSONEncoder().encode(entries).write(to: listURL(tvID), options: .atomic)
    }

    /// For the connected album. Throws rather than answering "none" when the list can't be read,
    /// because an empty list takes every sent picture off the TV.
    static func photoItems(tvID: UUID?, sourceID: UUID, group: String) throws -> [PhotoItem] {
        guard let tvID, let entries = entries(tvID) else { throw Problem.unreadable }
        return entries.map {
            PhotoItem(origin: .file(fileURL($0.id, tvID: tvID)), name: $0.name, group: group, sourceID: sourceID)
        }
    }

    static func deleteFiles(except keep: Set<UUID>, tvID: UUID) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder(tvID), includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "jpg" {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), !keep.contains(id) else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }
}
