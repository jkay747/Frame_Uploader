import Foundation
import os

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
    private let model: FraimicModel

    init(display: SavedDisplay) {
        model = display.fraimicModel ?? .standard
        id = display.id
        name = display.name
        renderSpec = display.renderSpec
        host = display.resolvedHost
    }

    private func endpoint(_ path: String) throws -> URL {
        guard !host.isEmpty, let url = URL(string: "http://\(host)\(path)") else {
            throw DisplayError.notSetUp(String(localized: "Enter the Fraimic's address (fraimic.local or its IP address) in the Frames window."))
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
        let wanted = model == .large ? Spectra6.largeBufferSize : Spectra6.standardBufferSize
        guard buffer.count == wanted else {
            throw DisplayError.badResponse(String(localized: "the saved picture: it was made for the other Fraimic canvas. Send the photos again"))
        }
        // Firmware 0.2.28 and later take the raw buffer at POST /api/image and say what's wrong when
        // they refuse it. Older firmware only has the portal's multipart /upload (and 0.2.21 hangs on
        // /api/image), so the version decides. Unknown version: /upload, which every firmware has.
        let firmware = await firmwareVersion()
        if let firmware, Self.supportsAPIImage(firmware) {
            do {
                try await post(buffer, to: "/api/image", multipart: false)
                return
            } catch DisplayError.http(let code, _) where code == 404 || code == 405 || code == 501 {
                // Not there after all: fall through to /upload.
            }
        }
        try await post(buffer, to: "/upload", multipart: true)
    }

    private func post(_ buffer: Data, to path: String, multipart: Bool) async throws {
        var request = URLRequest(url: try endpoint(path))
        request.httpMethod = "POST"
        // The 31.5" panel moves 2.4 times the data and answers only once its redraw has started.
        request.timeoutInterval = buffer.count == Spectra6.largeBufferSize ? 600 : 120
        let body: Data
        if multipart {
            let boundary = "PixtureFrame-\(UUID().uuidString)"
            var form = Data()
            form.append("--\(boundary)\r\n".data(using: .utf8)!)
            form.append("Content-Disposition: form-data; name=\"image\"; filename=\"image.bin\"\r\n".data(using: .utf8)!)
            form.append("Content-Type: application/octet-stream\r\n\r\n".data(using: .utf8)!)
            form.append(buffer)
            form.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
            body = form
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        } else {
            body = buffer
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.upload(for: request, from: body)
        } catch let error as URLError where error.code == .timedOut {
            // A long silence usually means it's drawing already; don't send it twice.
            throw DisplayError.unreachable(String(localized: "\(name) took too long to answer. It may still be drawing the picture."))
        } catch let error as URLError {
            throw DisplayError.unreachable(String(localized: "\(name) didn't answer at \(host) (\(error.localizedDescription)). It's probably asleep, with its Wi-Fi off: tap it to wake it, or set a wake schedule in the Fraimic app."))
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let reason = Self.errorReason(data)
            Self.log.error("Fraimic \(path, privacy: .public) answered \(status): \(reason ?? "-", privacy: .public)")
            if status == 503, reason == "sleeping" {
                throw DisplayError.unreachable(String(localized: "\(name) was going to sleep and didn't take the picture. It goes at its next wake."))
            }
            if status == 409 {
                throw DisplayError.unreachable(String(localized: "\(name) is busy (\(reason ?? String(localized: "drawing or recording"))). It'll get the picture on the next try."))
            }
            throw DisplayError.http(status, reason.map { "\(name) (\($0))" } ?? name)
        }
    }

    /// The `error` field of a JSON reply, or the start of a text one.
    private static func errorReason(_ data: Data) -> String? {
        if let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            if let error = json["error"] as? String { return error }
            if let message = json["message"] as? String { return message }
        }
        let text = String(decoding: data.prefix(200), as: UTF8.self)
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private static let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "fraimic")

    /// 0.2.28 or later, the first firmware seen taking `POST /api/image`.
    static func supportsAPIImage(_ version: String) -> Bool {
        let digits = version.drop { !$0.isNumber }
        let parts = digits.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        let padded = parts + Array(repeating: 0, count: max(0, 3 - parts.count))
        return padded.lexicographicallyPrecedes([0, 2, 28]) == false
    }

    /// Which canvas answers at `host`: `/api/info` on newer firmware, else the `/info` page, which
    /// names the panel ("Device Type: 31.5\" E-Ink"). Nil if the frame doesn't answer.
    static func detectModel(host: String) async -> FraimicModel? {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return nil }
        func fetch(_ path: String) async -> Data? {
            guard let url = URL(string: "http://\(host)\(path)") else { return nil }
            var request = URLRequest(url: url)
            request.timeoutInterval = 6
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return data
        }
        func model(in text: String) -> FraimicModel? {
            let lower = text.lowercased()
            if lower.contains("31.5") || lower.contains("2560") || lower.contains("el315") { return .large }
            if lower.contains("13.3") || lower.contains("1600") { return .standard }
            return nil
        }
        if let data = await fetch("/api/info"),
           let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            let device = json["device"] as? [String: Any] ?? [:]
            let display = json["display"] as? [String: Any] ?? [:]
            let fields: [Any?] = [
                json["display_type"], json["model"], json["device_type"], json["variant"], device["model"],
                display["width"], display["height"], json["display_width"], json["display_height"],
            ]
            let text = fields.compactMap { $0.map { "\($0)" } }.joined(separator: " ")
            if let found = model(in: text) { return found }
            if let page = await fetch("/info"), let found = model(in: String(decoding: page, as: UTF8.self)) {
                return found
            }
            return .standard
        }
        return nil
    }

    /// Sets the frame's own wake schedule (firmware 0.2.31 and later): it wakes every `minutes`, every
    /// day, and stays reachable for two minutes, which is when this Mac's rotation gets through.
    /// `minutes` nil turns scheduled wakes off.
    func setWakeSchedule(everyMinutes minutes: Int?) async throws {
        var request = URLRequest(url: try endpoint("/api/wake-schedule"))
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any]
        if let minutes {
            payload = [
                "enabled": true,
                "weekdays": ["mon", "tue", "wed", "thu", "fri", "sat", "sun"],
                "max_idle": 120,
                "interval_minutes": minutes,
            ]
        } else {
            payload = ["enabled": false]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw DisplayError.unreachable(String(localized: "\(name) didn't answer at \(host). Tap it to wake it, then try again."))
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 {
            throw DisplayError.badResponse(String(localized: "\(name): its firmware has no wake schedule yet (needs 0.2.31 or later)"))
        }
        guard (200..<300).contains(status) else {
            throw DisplayError.http(status, Self.errorReason(data).map { "\(name) (\($0))" } ?? name)
        }
    }

    private func firmwareVersion() async -> String? {
        guard let url = try? endpoint("/api/info") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 6
        guard let result = try? await URLSession.shared.data(for: request),
              let json = (try? JSONSerialization.jsonObject(with: result.0)) as? [String: Any]
        else {
            return nil
        }
        let device = json["device"] as? [String: Any]
        return (json["firmware_version"] ?? device?["firmware_version"]) as? String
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
            parts.append(String(localized: "battery \(percent.intValue.formatted(.percent))"))
        }
        if let firmware = json["firmware_version"] as? String {
            parts.append(String(localized: "firmware \(firmware)"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}
