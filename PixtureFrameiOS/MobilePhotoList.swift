import CoreTransferable
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A photo the user picked, copied into the app's temporary folder.
struct MobilePhoto: Identifiable {
    enum Status: Equatable {
        case pending
        case preparing
        case sending
        case sent
        case failed(String)
    }

    let id = UUID()
    let name: String
    let file: URL
    var fit = PhotoAdjustment.Fit.automatic
    /// What to send: the fit, with the crop already worked out. Finding faces may not work once the app is
    /// in the background, and this way the TV shows exactly what the preview showed.
    var adjustment = PhotoAdjustment()
    var preview: CGImage?
    var status = Status.pending

    var isWaiting: Bool {
        switch status {
        case .pending, .failed: return true
        case .preparing, .sending, .sent: return false
        }
    }
}

/// The photos on screen, waiting to go to the TV or sent already.
@MainActor
final class MobilePhotoList: ObservableObject {
    @Published private(set) var photos: [MobilePhoto] = []
    /// Picked photos still being copied in (they may be downloading from iCloud).
    @Published private(set) var loading = 0
    /// How many of the last picked photos couldn't be read.
    @Published var unreadable = 0

    var waiting: [MobilePhoto] { photos.filter(\.isWaiting) }

    init() {
        // Photos picked last time aren't kept.
        try? FileManager.default.removeItem(at: PickedPhotoFile.folder)
    }

    func add(_ items: [PhotosPickerItem]) async {
        unreadable = 0
        loading += items.count
        for item in items {
            do {
                guard let picked = try await item.loadTransferable(type: PickedPhotoFile.self) else {
                    throw PhotoProcessingError.unreadableImage
                }
                var photo = MobilePhoto(name: picked.name, file: picked.file)
                do {
                    (photo.preview, photo.adjustment) = try await Self.draw(picked.file, fit: photo.fit)
                    photos.append(photo)
                } catch {
                    try? FileManager.default.removeItem(at: picked.file)
                    throw error
                }
            } catch {
                unreadable += 1
            }
            loading -= 1
        }
    }

    func setFit(_ fit: PhotoAdjustment.Fit, for id: UUID) async {
        guard let photo = photos.first(where: { $0.id == id }), photo.fit != fit else { return }
        update(id) { $0.fit = fit }
        guard let (preview, adjustment) = try? await Self.draw(photo.file, fit: fit) else { return }
        update(id) {
            // The user may have picked yet another fit in the meantime.
            guard $0.fit == fit else { return }
            $0.preview = preview
            $0.adjustment = adjustment
            // It's a different picture now, so it can go to the TV again.
            $0.status = .pending
        }
    }

    func setStatus(_ status: MobilePhoto.Status, for id: UUID) {
        update(id) { $0.status = status }
    }

    func remove(_ id: UUID) {
        for photo in photos where photo.id == id { try? FileManager.default.removeItem(at: photo.file) }
        photos.removeAll { $0.id == id }
    }

    func removeAll() {
        for photo in photos { try? FileManager.default.removeItem(at: photo.file) }
        photos = []
    }

    /// Lets every photo be sent again, for a different TV.
    func resetStatuses() {
        for index in photos.indices { photos[index].status = .pending }
    }

    private func update(_ id: UUID, _ change: (inout MobilePhoto) -> Void) {
        guard let index = photos.firstIndex(where: { $0.id == id }) else { return }
        change(&photos[index])
    }

    /// Works out how the photo fills the TV's screen, and draws a small version of that.
    private static func draw(_ file: URL, fit: PhotoAdjustment.Fit) async throws -> (CGImage, PhotoAdjustment) {
        try await Task.detached(priority: .utility) {
            let image = try ImageLoader.image(from: file, maxPixelSize: PhotoProcessor.detectionPixelSize)
            var adjustment = PhotoAdjustment(fit: fit)
            if adjustment.resolvedMode(for: CGSize(width: image.width, height: image.height)) == .smartCrop {
                adjustment.crop = PhotoProcessor.shared.automaticCrop(for: image)
            }
            let preview = try PhotoProcessor.shared.makePreview(from: image, adjustment: adjustment).image
            return (preview, adjustment)
        }.value
    }
}

/// Copies a photo out of the picker as a file, so a big selection doesn't sit in memory.
private struct PickedPhotoFile: Transferable {
    let file: URL
    let name: String

    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PickedPhotos", isDirectory: true)

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let original = received.file
            let copy = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(original.pathExtension)
            try FileManager.default.copyItem(at: original, to: copy)
            return PickedPhotoFile(file: copy, name: original.deletingPathExtension().lastPathComponent)
        }
    }
}
