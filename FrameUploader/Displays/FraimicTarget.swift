import Foundation

/// Pictures prepared for a Fraimic or Meural, kept on this Mac. The frame shows one at a time; the rotation
/// in `DisplayStore` sends the next one when it's due.
enum FraimicLibrary {
    static func directory(for displayID: UUID) -> URL {
        AppSupport.directory
            .appendingPathComponent("Displays", isDirectory: true)
            .appendingPathComponent(displayID.uuidString, isDirectory: true)
    }

    static func bufferURL(for displayID: UUID, item: String) -> URL {
        directory(for: displayID).appendingPathComponent("\(item).bin")
    }

    static func previewURL(for displayID: UUID, item: String) -> URL {
        directory(for: displayID).appendingPathComponent("\(item).png")
    }

    /// Items in the order they were sent, keeping only those still on disk.
    static func itemIDs(for displayID: UUID, records: [DisplaySendRecord]) -> [String] {
        records
            .sorted { $0.sentAt < $1.sentAt }
            .map(\.remoteID)
            .filter { FileManager.default.fileExists(atPath: bufferURL(for: displayID, item: $0).path) }
    }
}

/// A Fraimic E Ink canvas on this network.
///
/// Its local web server has no sign-in. `POST /upload` (multipart field `image`, a raw 960,000-byte
/// Spectra 6 buffer) works on every firmware seen; the frame draws it in about 20–30 seconds.
/// `GET /api/battery` is a cheap check that it's awake. While asleep its Wi-Fi is off.
final class FraimicTarget: DisplayTarget {
    let id: UUID
    let kind = DisplayKind.fraimic
    let name: String
    let capabilities: DisplayCapabilities = [.list, .delete, .showsOneImage, .liveStatus, .localNetwork, .sleeps]
    let renderSpec: RenderSpec
    private let host: String

    init(display: SavedDisplay) {
        id = display.id
        name = display.name
        renderSpec = display.renderSpec
        host = display.resolvedHost
    }

    private func endpoint(_ path: String) throws -> URL {
        guard !host.isEmpty, let url = URL(string: "http://\(host)\(path)") else {
            throw DisplayError.notSetUp("Enter the Fraimic's address (fraimic.local or its IP address) in the Frames window.")
        }
        return url
    }

    /// Sending only stores the picture on this Mac; `show` puts it on the frame.
    func prepare() async throws {
        try FileManager.default.createDirectory(at: FraimicLibrary.directory(for: id), withIntermediateDirectories: true)
        _ = try endpoint("/")
    }

    func send(_ image: RenderedImage, name: String) async throws -> String {
        let item = UUID().uuidString
        try image.payload.write(to: FraimicLibrary.bufferURL(for: id, item: item), options: .atomic)
        try image.viewable.write(to: FraimicLibrary.previewURL(for: id, item: item), options: .atomic)
        return item
    }

    func remove(_ ids: [String]) async throws {
        for item in ids {
            try? FileManager.default.removeItem(at: FraimicLibrary.bufferURL(for: id, item: item))
            try? FileManager.default.removeItem(at: FraimicLibrary.previewURL(for: id, item: item))
        }
    }

    func list() async throws -> [RemoteItem] {
        let folder = FraimicLibrary.directory(for: id)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return files
            .filter { $0.hasSuffix(".bin") }
            .map { RemoteItem(id: String($0.dropLast(4)), name: $0) }
    }

    func show(_ item: String) async throws {
        let buffer = try Data(contentsOf: FraimicLibrary.bufferURL(for: id, item: item))
        guard buffer.count == Spectra6.panelWidth * Spectra6.panelHeight / 2 else {
            throw DisplayError.badResponse("the saved picture (wrong size, \(buffer.count) bytes)")
        }
        let boundary = "FrameUploader-\(UUID().uuidString)"
        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"image\"; filename=\"image.bin\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: application/octet-stream\r\n\r\n".data(using: .utf8)!)
        body.append(buffer)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var request = URLRequest(url: try endpoint("/upload"))
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        do {
            let (_, response) = try await URLSession.shared.upload(for: request, from: body)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else { throw DisplayError.http(status, name) }
        } catch let error as URLError where error.code == .timedOut {
            // A long silence usually means it's drawing already; don't send it twice.
            throw DisplayError.unreachable("\(name) took too long to answer. It may still be drawing the picture.")
        } catch let error as URLError {
            throw DisplayError.unreachable("\(name) didn't answer at \(host) (\(error.localizedDescription)). It may be asleep: tap it to wake it, or set its wake schedule in the Fraimic app.")
        }
    }

    func isReachable() async -> Bool? {
        guard let url = try? endpoint("/api/battery") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 4
        guard let result = try? await URLSession.shared.data(for: request) else { return false }
        return ((result.1 as? HTTPURLResponse)?.statusCode ?? 0) == 200
    }

    /// Battery and firmware, if the frame says. Field names vary by firmware, so this reads what it finds.
    func info() async -> String? {
        guard let url = try? endpoint("/api/info") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        guard let result = try? await URLSession.shared.data(for: request),
              let json = (try? JSONSerialization.jsonObject(with: result.0)) as? [String: Any]
        else {
            return nil
        }
        var parts: [String] = []
        if let battery = json["battery"] as? [String: Any], let percent = battery["percent"] as? NSNumber {
            parts.append("battery \(percent.intValue)%")
        }
        if let firmware = json["firmware_version"] as? String {
            parts.append("firmware \(firmware)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}
