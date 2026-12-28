import Foundation

/// A NETGEAR Meural Canvas on this network, through its local remote-control web server.
///
/// `POST /remote/postcard` (multipart field `photo`, `image/jpeg`) puts a photo on screen at once,
/// with no NETGEAR sign-in. The Canvas shows a postcard as a preview: it goes back to its own
/// playlist when the preview time set for it runs out, or after it sleeps or restarts. So, like the
/// Fraimic, this Mac keeps the pictures and sends the next one when the rotation is due.
/// The embedded server drops kept-alive connections now and then, so every request closes its own.
final class MeuralTarget: DisplayTarget {
    let id: UUID
    let kind = DisplayKind.meural
    let name: String
    let capabilities: DisplayCapabilities = [.list, .delete, .showsOneImage, .liveStatus, .localNetwork]
    let renderSpec: RenderSpec
    private let host: String

    init(display: SavedDisplay) {
        id = display.id
        name = display.name
        renderSpec = display.renderSpec
        host = display.resolvedHost
    }

    private func endpoint(_ path: String) throws -> URL {
        guard !host.isEmpty, let url = URL(string: "http://\(host)/remote/\(path)") else {
            throw DisplayError.notSetUp(String(localized: "Enter the Meural's IP address in the Other Frames window. It's in the Meural app under the Canvas's settings, or in your router's list of devices."))
        }
        return url
    }

    /// Sending only stores the picture on this Mac; `show` puts it on the Canvas.
    func prepare() async throws {
        try FileManager.default.createDirectory(at: FraimicLibrary.directory(for: id), withIntermediateDirectories: true)
        _ = try endpoint("identify/")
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
        let jpeg = try Data(contentsOf: FraimicLibrary.bufferURL(for: id, item: item))
        let boundary = "FrameUploader-\(UUID().uuidString)"
        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"photo\"; filename=\"photo.jpg\"\r\n".data(using: .utf8)!)
        // The Canvas takes image/jpeg, not image/jpg.
        body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
        body.append(jpeg)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var request = URLRequest(url: try endpoint("postcard"))
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("close", forHTTPHeaderField: "Connection")
        let reply: (Data, URLResponse)
        do {
            reply = try await URLSession.shared.upload(for: request, from: body)
        } catch let error as URLError {
            throw DisplayError.unreachable(String(localized: "\(name) didn't answer at \(host) (\(error.localizedDescription)). Check it's on, awake and on this network."))
        }
        let (data, response) = reply
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw DisplayError.http(status, name) }
        // It answers {"status": "pass", "response": …}; anything else is a refusal.
        if let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let result = json["status"] as? String, result != "pass" {
            let reason = json["response"].map { "\($0)" } ?? result
            throw DisplayError.unreachable(String(localized: "\(name) didn't take the picture: \(reason)"))
        }
    }

    func isReachable() async -> Bool? {
        guard let url = try? endpoint("identify/") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        request.setValue("close", forHTTPHeaderField: "Connection")
        guard let result = try? await URLSession.shared.data(for: request) else { return false }
        return ((result.1 as? HTTPURLResponse)?.statusCode ?? 0) == 200
    }

    /// The Canvas's own name and model, if it says.
    func info() async -> String? {
        guard let url = try? endpoint("identify/") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        request.setValue("close", forHTTPHeaderField: "Connection")
        guard let result = try? await URLSession.shared.data(for: request),
              let json = (try? JSONSerialization.jsonObject(with: result.0)) as? [String: Any],
              let details = json["response"] as? [String: Any]
        else {
            return nil
        }
        let parts = ["alias", "model", "version"].compactMap { key in details[key].map { "\($0)" } }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}
