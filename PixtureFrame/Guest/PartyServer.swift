import Foundation
import Network
import os

/// A small web server on the Mac, on the home Wi-Fi only, that lets party guests add photos from
/// their phones: they scan the QR code on the TV, open the page, pick photos and send them.
///
/// It answers only on a secret path (`/p/<token>/`), takes only images (checked by the caller), and
/// accepts at most `maxBodyBytes` per request. It's plain HTTP inside the home network; nothing is
/// reachable from the internet.
final class PartyServer: @unchecked Sendable {
    struct Upload: Sendable {
        var fileName: String
        var data: Data
    }

    struct Submission: Sendable {
        var guestName: String
        var email: String
        var uploads: [Upload]
    }

    /// Called on the main actor for each submission; returns how many photos were accepted.
    typealias Handler = @MainActor @Sendable (Submission) async -> Int

    static let preferredPort: UInt16 = 8640
    static let maxBodyBytes = 150 * 1024 * 1024

    let token: String
    private let handler: Handler
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.kay2ventures.FrameUploader.party-server")
    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "party-server")
    private(set) var port: UInt16?
    var partyName = PartyUploads.defaultPartyName

    init(token: String, handler: @escaping Handler) {
        self.token = token
        self.handler = handler
    }

    /// Starts listening; returns the port. Tries the usual port first so a printed QR code keeps working.
    func start() async throws -> UInt16 {
        let listener: NWListener
        if let fixed = try? NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: Self.preferredPort)!) {
            listener = fixed
        } else {
            listener = try NWListener(using: .tcp)
        }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        return try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            listener.stateUpdateHandler = { [weak self] state in
                guard !once.done else { return }
                switch state {
                case .ready:
                    once.done = true
                    let port = listener.port?.rawValue ?? Self.preferredPort
                    self?.port = port
                    continuation.resume(returning: port)
                case .failed(let error):
                    once.done = true
                    continuation.resume(throwing: error)
                case .cancelled:
                    once.done = true
                    continuation.resume(throwing: CancellationError())
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    /// Updated only on the server's serial queue.
    private final class Once: @unchecked Sendable {
        var done = false
    }

    func stop() {
        listener?.cancel()
        listener = nil
        port = nil
    }

    // MARK: - Connections

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if error != nil {
                connection.cancel()
                return
            }
            switch Self.parse(buffer) {
            case .needMore:
                if isComplete || buffer.count > Self.maxBodyBytes + 64 * 1024 {
                    self.respond(connection, status: "413 Payload Too Large", html: self.page(message: String(localized: "That was too much at once. Try fewer photos at a time.")))
                } else {
                    self.receive(on: connection, buffer: buffer)
                }
            case .tooLarge:
                self.respond(connection, status: "413 Payload Too Large", html: self.page(message: String(localized: "That was too much at once. Try fewer photos at a time.")))
            case .bad:
                self.respond(connection, status: "400 Bad Request", html: "Bad request")
            case .request(let request):
                self.handle(request, on: connection)
            }
        }
    }

    private struct Request {
        var method: String
        var path: String
        var headers: [String: String]
        var body: Data
    }

    private enum ParseResult {
        case needMore
        case tooLarge
        case bad
        case request(Request)
    }

    private static func parse(_ buffer: Data) -> ParseResult {
        guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            return buffer.count > 64 * 1024 ? .bad : .needMore
        }
        guard let head = String(data: buffer[buffer.startIndex..<headerEnd.lowerBound], encoding: .utf8) else { return .bad }
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return .bad }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        if length > maxBodyBytes { return .tooLarge }
        let bodyStart = headerEnd.upperBound
        guard buffer.count - (bodyStart - buffer.startIndex) >= length else { return .needMore }
        let body = buffer[bodyStart..<(bodyStart + length)]
        return .request(Request(method: String(requestLine[0]), path: String(requestLine[1]), headers: headers, body: Data(body)))
    }

    private func handle(_ request: Request, on connection: NWConnection) {
        let base = "/p/\(token)"
        let path = request.path.components(separatedBy: "?")[0]
        switch (request.method, path) {
        case ("GET", base), ("GET", base + "/"):
            respond(connection, status: "200 OK", html: page(message: nil))
        case ("POST", base + "/upload"):
            guard let type = request.headers["content-type"], let boundary = Self.boundary(from: type) else {
                respond(connection, status: "400 Bad Request", html: page(message: String(localized: "Something went wrong. Please try again.")))
                return
            }
            let submission = Self.submission(from: request.body, boundary: boundary)
            guard !submission.uploads.isEmpty else {
                respond(connection, status: "200 OK", html: page(message: String(localized: "Pick at least one photo, then tap Send.")))
                return
            }
            let handler = self.handler
            Task { @MainActor in
                let accepted = await handler(submission)
                let total = submission.uploads.count
                let message: String
                if accepted == 0 {
                    message = String(localized: "Those didn't come through as photos. Try again, or pick different ones.")
                } else {
                    let thanks = String(localized: "Thanks! \(accepted) photos added. They'll show up on the screen in a minute.")
                    let skipped = total > accepted ? String(localized: "\(total - accepted) couldn't be read.") : ""
                    let mail = submission.email.isEmpty ? "" : String(localized: "We'll email you a link to everyone's photos after the party.")
                    message = [thanks, skipped, mail].filter { !$0.isEmpty }.joined(separator: " ")
                }
                self.respond(connection, status: "200 OK", html: self.page(message: message))
            }
        default:
            respond(connection, status: "404 Not Found", html: "Not found")
        }
    }

    private func respond(_ connection: NWConnection, status: String, html: String) {
        let body = Data(html.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - Multipart

    private static func boundary(from contentType: String) -> String? {
        guard contentType.lowercased().hasPrefix("multipart/form-data") else { return nil }
        for part in contentType.components(separatedBy: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("boundary=") {
                return String(trimmed.dropFirst("boundary=".count)).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
        }
        return nil
    }

    private static func submission(from body: Data, boundary: String) -> Submission {
        var result = Submission(guestName: "", email: "", uploads: [])
        let delimiter = Data("--\(boundary)".utf8)
        let headerBreak = Data("\r\n\r\n".utf8)
        var searchFrom = body.startIndex
        var partStarts: [Range<Data.Index>] = []
        while let range = body.range(of: delimiter, in: searchFrom..<body.endIndex) {
            partStarts.append(range)
            searchFrom = range.upperBound
        }
        for (index, start) in partStarts.enumerated() where index + 1 < partStarts.count {
            // Each part: CRLF, headers, CRLF CRLF, content, CRLF, next delimiter.
            let partRange = start.upperBound..<partStarts[index + 1].lowerBound
            guard let split = body.range(of: headerBreak, in: partRange),
                  let headers = String(data: body[partRange.lowerBound..<split.lowerBound], encoding: .utf8)
            else {
                continue
            }
            var contentEnd = partRange.upperBound
            if contentEnd - split.upperBound >= 2 { contentEnd -= 2 }
            let content = Data(body[split.upperBound..<contentEnd])
            let name = attribute("name", in: headers)
            if let fileName = attribute("filename", in: headers) {
                if !content.isEmpty, result.uploads.count < 60 {
                    result.uploads.append(Upload(fileName: fileName, data: content))
                }
            } else if name == "name" {
                result.guestName = String(decoding: content.prefix(80), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if name == "email" {
                let email = String(decoding: content.prefix(200), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if email.contains("@"), email.contains("."), !email.contains(" ") { result.email = email }
            }
        }
        return result
    }

    private static func attribute(_ key: String, in headers: String) -> String? {
        for line in headers.components(separatedBy: "\r\n") where line.lowercased().hasPrefix("content-disposition") {
            for piece in line.components(separatedBy: ";") {
                let trimmed = piece.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("\(key)=") {
                    return String(trimmed.dropFirst(key.count + 1)).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                }
            }
        }
        return nil
    }

    // MARK: - Page

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// The app's language, for the page's lang attribute.
    private static var language: String { Bundle.main.preferredLocalizations.first ?? "en" }

    private func page(message: String?) -> String {
        let heading = Self.escape(String(localized: "Add your photos to \(partyName)"))
        let intro = Self.escape(String(localized: "Pick photos from your phone and they'll join the slideshow on the screen."))
        let photosLabel = Self.escape(String(localized: "Photos"))
        let nameLabel = Self.escape(String(localized: "Your name"))
        let optional = Self.escape(String(localized: "(optional)"))
        let emailLabel = Self.escape(String(localized: "Email"))
        let emailNote = Self.escape(String(localized: "(optional, to get a link to everyone's photos afterwards)"))
        let send = Self.escape(String(localized: "Send Photos"))
        let privacy = Self.escape(String(localized: "Your photos go to the host's Mac on this Wi-Fi network, not to the internet. Your email is only used to send you the link."))
        let note = message.map { "<p class=\"note\">\(Self.escape($0))</p>" } ?? ""
        return """
        <!DOCTYPE html>
        <html lang="\(Self.language)"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(heading)</title>
        <style>
        body{font-family:-apple-system,system-ui,sans-serif;margin:0;padding:24px;background:#111;color:#f5f5f5;max-width:520px;margin:auto}
        h1{font-size:1.6em;margin:.2em 0}p{line-height:1.45;color:#ccc}
        label{display:block;margin:16px 0 6px;font-weight:600}
        input[type=text],input[type=email]{width:100%;box-sizing:border-box;padding:12px;border-radius:10px;border:1px solid #444;background:#1c1c1e;color:#fff;font-size:16px}
        input[type=file]{width:100%;padding:14px 0;font-size:16px}
        button{margin-top:22px;width:100%;padding:16px;font-size:18px;font-weight:600;border:0;border-radius:12px;background:#ff9f0a;color:#111}
        .note{background:#2c2c2e;padding:14px;border-radius:10px;color:#fff}
        small{color:#999}
        </style></head><body>
        <h1>🎉 \(heading)</h1>
        <p>\(intro)</p>
        \(note)
        <form method="post" action="/p/\(token)/upload" enctype="multipart/form-data">
        <label for="photos">\(photosLabel)</label>
        <input id="photos" type="file" name="photos" accept="image/*" multiple required>
        <label for="name">\(nameLabel) <small>\(optional)</small></label>
        <input id="name" type="text" name="name" maxlength="60" autocomplete="name">
        <label for="email">\(emailLabel) <small>\(emailNote)</small></label>
        <input id="email" type="email" name="email" maxlength="120" autocomplete="email">
        <button type="submit">\(send)</button>
        </form>
        <p><small>\(privacy)</small></p>
        </body></html>
        """
    }
}
