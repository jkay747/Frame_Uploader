import CoreGraphics
import CryptoKit
import Foundation

/// Small copies of the pictures on each TV and frame, so the app can show what was last there when it opens,
/// whether or not anything answers. What's on a TV is listed in `TVPhotoIndex`, and what was sent to another
/// frame in `DisplayStore`; this only writes and reads the pictures, and tells views when something changed.
@MainActor
final class SavedPictures: ObservableObject {
    static let shared = SavedPictures()

    /// Goes up each time a list or a picture is saved or deleted.
    @Published private(set) var version = 0

    nonisolated static let maxPixelSize = 480

    func changed() { version &+= 1 }

    /// Shrinks a picture that's being sent and keeps it at `url`, without holding up the send.
    func save(_ picture: Data, to url: URL) {
        Task.detached(priority: .utility) {
            guard let small = try? ImageLoader.image(from: picture, maxPixelSize: Self.maxPixelSize),
                  let jpeg = try? PhotoProcessor.shared.jpegData(small, quality: 0.7)
            else {
                return
            }
            Self.write(jpeg, to: url)
            await SavedPictures.shared.changed()
        }
    }

    nonisolated static func write(_ data: Data, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    /// The first of these that's on disk.
    nonisolated static func image(at urls: [URL]) async -> CGImage? {
        await Task.detached(priority: .userInitiated) {
            for url in urls where FileManager.default.fileExists(atPath: url.path) {
                if let image = try? ImageLoader.image(from: url, maxPixelSize: maxPixelSize) { return image }
            }
            return nil
        }.value
    }

    // MARK: - Frames other than Samsung TVs

    /// Where the copy of a picture sent to a frame is kept. It goes when the frame is removed, with its folder.
    /// IDs can be file names or anything a service makes up, so the file is named after a hash.
    nonisolated static func frameURL(_ displayID: UUID, item: String) -> URL {
        let name = SHA256.hash(data: Data(item.utf8)).map { String(format: "%02x", $0) }.joined()
        return FraimicLibrary.directory(for: displayID)
            .appendingPathComponent("saved", isDirectory: true)
            .appendingPathComponent(name + ".jpg")
    }

    /// Fraimic, Meural and web feed pictures already have a full-size preview on this Mac.
    nonisolated static func frameURLs(_ displayID: UUID, item: String) -> [URL] {
        let preview = FraimicLibrary.previewURL(for: displayID, item: item)
        // A folder's items are paths, which don't name a preview.
        return item.contains("/") ? [frameURL(displayID, item: item)] : [frameURL(displayID, item: item), preview]
    }
}
