import AppKit
import Foundation

/// A frame with its own email address, such as Skylight (up to 25 MB of photos per email).
///
/// Photos go out through the Mac's mail app: the app opens a new message with the photos attached
/// and the frame's address filled in, and the user presses Send. No mail password is stored.
final class EmailTarget: DisplayTarget {
    let id: UUID
    let kind = DisplayKind.email
    let name: String
    let capabilities: DisplayCapabilities = [.userFinishesSend]
    let renderSpec: RenderSpec
    private let address: String

    /// Kept under Skylight's 25 MB, leaving room for the email's own encoding overhead (about a third).
    static let bytesPerEmail = 17_000_000

    init(display: SavedDisplay) {
        id = display.id
        name = display.name
        renderSpec = display.renderSpec
        address = (display.emailAddress ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func prepare() async throws {
        guard address.contains("@") else {
            throw DisplayError.notSetUp(String(localized: "Enter \(name)'s email address in the Frames window."))
        }
        let available = await MainActor.run { NSSharingService(named: .composeEmail) != nil }
        guard available else {
            throw DisplayError.notSetUp(String(localized: "This Mac has no mail app set up to send email. Set up Mail, then try again."))
        }
    }

    func send(_ image: RenderedImage, name: String) async throws -> String {
        try await sendBatch([(image, name)])[0]
    }

    func sendBatch(_ images: [(image: RenderedImage, name: String)]) async throws -> [String] {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("FrameUploader-Email-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        var groups: [[URL]] = [[]]
        var groupBytes = 0
        var ids: [String] = []
        for (index, entry) in images.enumerated() {
            let file = folder.appendingPathComponent(DisplayFileName.make(entry.name, index: index + 1, ext: entry.image.fileExtension))
            try entry.image.payload.write(to: file)
            if groupBytes + entry.image.payload.count > Self.bytesPerEmail, !(groups.last ?? []).isEmpty {
                groups.append([])
                groupBytes = 0
            }
            groups[groups.count - 1].append(file)
            groupBytes += entry.image.payload.count
            ids.append("email:\(file.lastPathComponent)")
        }

        let recipient = address
        let total = groups.count
        for (number, files) in groups.enumerated() where !files.isEmpty {
            let opened = await MainActor.run { () -> Bool in
                guard let service = NSSharingService(named: .composeEmail) else { return false }
                service.recipients = [recipient]
                service.subject = total > 1 ? String(localized: "Photos (\(number + 1) of \(total))") : String(localized: "Photos")
                guard service.canPerform(withItems: files) else { return false }
                service.perform(withItems: files)
                return true
            }
            guard opened else {
                throw DisplayError.notSetUp(String(localized: "Couldn't open a new email in your mail app."))
            }
        }
        return ids
    }
}

/// Writes photos into a folder, such as a USB drive or SD card for a Frameo, Pexar or TCL frame.
final class FolderExportTarget: DisplayTarget {
    let id: UUID
    let kind = DisplayKind.folderExport
    let name: String
    let capabilities: DisplayCapabilities = [.list, .delete]
    let renderSpec: RenderSpec
    private let bookmark: Data?
    private var folder: URL?

    init(display: SavedDisplay) {
        id = display.id
        name = display.name
        renderSpec = display.renderSpec
        bookmark = display.folderBookmark
    }

    deinit {
        folder?.stopAccessingSecurityScopedResource()
    }

    func prepare() async throws {
        guard let bookmark else {
            throw DisplayError.notSetUp(String(localized: "Choose a folder for \(name) in the Frames window."))
        }
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &isStale) else {
            throw DisplayError.notSetUp(String(localized: "The folder for \(name) can't be found. If it's on a card or drive, plug it in, or choose the folder again."))
        }
        guard url.startAccessingSecurityScopedResource() else {
            throw DisplayError.notSetUp(String(localized: "PixtureFrame isn't allowed to write to that folder any more. Choose it again in the Frames window."))
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            url.stopAccessingSecurityScopedResource()
            throw DisplayError.notSetUp(String(localized: "\(url.lastPathComponent) isn't connected. Plug in the card or drive, then try again."))
        }
        folder = url
    }

    func send(_ image: RenderedImage, name: String) async throws -> String {
        guard let folder else { throw DisplayError.notSetUp(String(localized: "The folder isn't ready.")) }
        let existing = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        var index = existing.count + 1
        var fileName = DisplayFileName.make(name, index: index, ext: image.fileExtension)
        while existing.contains(fileName) {
            index += 1
            fileName = DisplayFileName.make(name, index: index, ext: image.fileExtension)
        }
        try image.payload.write(to: folder.appendingPathComponent(fileName), options: .atomic)
        return fileName
    }

    /// Deletes only files this app wrote (by name, from its send history).
    func remove(_ ids: [String]) async throws {
        guard let folder else { return }
        for fileName in ids where !fileName.contains("/") {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(fileName))
        }
    }

    func list() async throws -> [RemoteItem] {
        guard let folder else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return files.filter { !$0.hasPrefix(".") }.map { RemoteItem(id: $0, name: $0) }
    }

    func finish() async {
        folder?.stopAccessingSecurityScopedResource()
        folder = nil
    }
}
