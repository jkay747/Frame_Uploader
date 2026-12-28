import AVFoundation
import Foundation

// MARK: - OpenAI

/// OpenAI's image API (`POST /v1/images/generations`), with the user's own API key.
struct OpenAIImageClient {
    var apiKey: String
    var model: String
    /// "low", "medium" or "high".
    var quality: String

    /// Paints `prompt` and returns the picture (PNG).
    func generate(prompt: String, portrait: Bool) async throws -> Data {
        guard !apiKey.isEmpty else {
            throw AIArtError.notSetUp(String(localized: "Add your OpenAI API key under Settings in the AI Art window."))
        }
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/images/generations")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": model.isEmpty ? "gpt-image-2" : model,
            "prompt": prompt,
            "size": portrait ? "1024x1536" : "1536x1024",
            "quality": quality,
            "n": 1,
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await AIArtHTTP.send(request, service: "OpenAI")
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(status) else {
            let message = (json?["error"] as? [String: Any])?["message"] as? String
            if status == 401 { throw AIArtError.rejected(String(localized: "OpenAI didn't accept the API key. Check it under Settings.")) }
            throw AIArtError.rejected(message.map { String(localized: "OpenAI answered with error \(status): \($0)") } ?? String(localized: "OpenAI answered with error \(status)."))
        }
        guard let first = (json?["data"] as? [[String: Any]])?.first else {
            throw AIArtError.rejected(String(localized: "OpenAI sent no picture back."))
        }
        if let base64 = first["b64_json"] as? String, let png = Data(base64Encoded: base64) {
            return png
        }
        if let link = first["url"] as? String, let url = URL(string: link) {
            let (png, _) = try await AIArtHTTP.send(URLRequest(url: url), service: "OpenAI")
            return png
        }
        throw AIArtError.rejected(String(localized: "OpenAI sent no picture back."))
    }
}

// MARK: - Fraimic voice art

/// Fraimic's own voice-to-art service, reached the way the frame reaches it: upload a WAV recording
/// (16 kHz, 16-bit mono), then "finalize", which transcribes it, paints the picture with the Fraimic
/// account's AI credits and returns the finished panel buffer for that frame.
///
/// Fraimic doesn't publish this API. The calls follow the open-source Home Assistant integration's
/// "Use Fraimic's AI" mode (github.com/kristofferR/ha-fraimic-eink, MIT), so it can stop working if
/// Fraimic changes it. The frame's device key identifies the frame and its account.
struct FraimicVoiceArtClient {
    static let base = "https://origin.fraimic.com"

    var deviceKey: String
    var userID: String

    func generate(recording wav: Data, portrait: Bool) async throws -> Data {
        guard !deviceKey.isEmpty else {
            throw AIArtError.notSetUp(String(localized: "Add your Fraimic's device key under Settings in the AI Art window."))
        }
        var identity: [String: Any] = ["device_key": deviceKey]
        if !userID.isEmpty { identity["user_id"] = userID }

        // 1. Where to upload the recording.
        let grant = try await postJSON("/api/v1/upload/audio/presign", identity, timeout: 30)
        guard let uploadLink = grant["url"] as? String, let uploadURL = URL(string: uploadLink),
              uploadURL.scheme == "https", let key = grant["key"] as? String
        else {
            throw AIArtError.rejected((grant["message"] as? String).map { String(localized: "Fraimic: \($0)") } ?? String(localized: "Fraimic didn't give an upload address."))
        }
        let fields = grant["fields"] as? [String: String] ?? [:]

        // 2. The recording, as a form post to the signed address.
        let boundary = "PixtureFrame-\(UUID().uuidString)"
        var form = Data()
        for (name, value) in fields {
            form.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
        }
        form.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"recording.wav\"\r\nContent-Type: audio/wav\r\n\r\n")
        form.append(wav)
        form.append("\r\n--\(boundary)--\r\n")
        var upload = URLRequest(url: uploadURL)
        upload.httpMethod = "POST"
        upload.timeoutInterval = 60
        upload.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        upload.httpBody = form
        let (_, uploadResponse) = try await AIArtHTTP.send(upload, service: "Fraimic")
        let uploadStatus = (uploadResponse as? HTTPURLResponse)?.statusCode ?? 0
        guard [200, 201, 204].contains(uploadStatus) else {
            throw AIArtError.rejected(String(localized: "Fraimic didn't take the recording (error \(uploadStatus))."))
        }

        // 3. Transcribe, paint and convert for the panel.
        var finalize = identity
        finalize["key"] = key
        finalize["orientation"] = portrait ? "portrait" : "landscape"
        let result = try await postJSON("/api/v1/upload/audio/finalize", finalize, timeout: 300)
        guard let panelLink = result["presigned_url"] as? String, let panelURL = URL(string: panelLink), panelURL.scheme == "https" else {
            throw AIArtError.rejected((result["message"] as? String).map { String(localized: "Fraimic: \($0)") } ?? String(localized: "Fraimic sent no picture back."))
        }
        let (panel, panelResponse) = try await AIArtHTTP.send(URLRequest(url: panelURL), service: "Fraimic")
        guard (panelResponse as? HTTPURLResponse)?.statusCode == 200 else {
            throw AIArtError.rejected(String(localized: "Couldn't download the picture from Fraimic."))
        }
        return panel
    }

    private func postJSON(_ path: String, _ body: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: Self.base + path)!)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await AIArtHTTP.send(request, service: "Fraimic")
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        switch status {
        case 200..<300:
            if json["success"] as? Bool == false {
                throw AIArtError.rejected((json["message"] as? String).map { String(localized: "Fraimic: \($0)") } ?? String(localized: "Fraimic refused the request."))
            }
            return json
        case 401, 403, 404:
            throw AIArtError.rejected(String(localized: "Fraimic didn't recognise the device key. Check it under Settings, and that the frame is on your Fraimic account."))
        case 402, 429:
            throw AIArtError.rejected(String(localized: "Fraimic refused: probably out of AI credits. Top up at app.fraimic.com."))
        default:
            let detail = json["detail"].map { "\($0)" } ?? json["message"] as? String
            throw AIArtError.rejected(detail.map { String(localized: "Fraimic answered with error \(status): \($0)") } ?? String(localized: "Fraimic answered with error \(status)."))
        }
    }
}

// MARK: - Shared

enum AIArtError: LocalizedError {
    case notSetUp(String)
    case rejected(String)
    case offline(String)

    var errorDescription: String? {
        switch self {
        case .notSetUp(let text), .rejected(let text), .offline(let text): return text
        }
    }
}

enum AIArtHTTP {
    static func send(_ request: URLRequest, service: String) async throws -> (Data, URLResponse) {
        do {
            return try await URLSession.shared.data(for: request)
        } catch let error as URLError where error.code == .timedOut {
            throw AIArtError.offline(String(localized: "\(service) took too long to answer. Try again."))
        } catch let error as URLError {
            throw AIArtError.offline(String(localized: "Couldn't reach \(service): \(error.localizedDescription)"))
        }
    }
}

private extension Data {
    mutating func append(_ text: String) { append(Data(text.utf8)) }
}

// MARK: - Audio

/// 16 kHz, 16-bit mono PCM, the format the Fraimic records and sends.
enum VoiceAudio {
    static let sampleRate: Double = 16_000
    static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: 1, interleaved: true)!

    /// A WAV file around raw 16 kHz mono 16-bit samples.
    static func wav(_ pcm: Data) -> Data {
        var out = Data()
        func le32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { out.append(contentsOf: $0) } }
        func le16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { out.append(contentsOf: $0) } }
        out.append(Data("RIFF".utf8)); le32(UInt32(36 + pcm.count)); out.append(Data("WAVE".utf8))
        out.append(Data("fmt ".utf8)); le32(16); le16(1); le16(1)
        le32(UInt32(sampleRate)); le32(UInt32(sampleRate) * 2); le16(2); le16(16)
        out.append(Data("data".utf8)); le32(UInt32(pcm.count))
        out.append(pcm)
        return out
    }

    /// The samples of a WAV this app made (44-byte header).
    static func pcm(fromWAV wav: Data) -> Data {
        wav.count > 44 ? wav.subdata(in: 44..<wav.count) : Data()
    }

    /// `seconds` of silence, to separate spoken parts.
    static func silence(_ seconds: Double) -> Data {
        Data(count: Int(sampleRate * seconds) * 2)
    }

    /// Speaks `text` with the system voice and returns it as 16 kHz mono samples, so typed prompts
    /// (and the chosen style) can go to Fraimic, which only listens.
    static func speak(_ text: String) async throws -> Data {
        let synthesizer = AVSpeechSynthesizer()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: Locale.current.identifier.replacingOccurrences(of: "_", with: "-"))
            ?? AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.95
        let resampler = PCM16Resampler()
        return try await withCheckedThrowingContinuation { continuation in
            var pcm = Data()
            var finished = false
            synthesizer.write(utterance) { buffer in
                guard !finished else { return }
                guard let buffer = buffer as? AVAudioPCMBuffer, buffer.frameLength > 0 else {
                    finished = true
                    _ = synthesizer // kept alive until the speech is written
                    if pcm.isEmpty {
                        continuation.resume(throwing: AIArtError.rejected(String(localized: "This Mac couldn't speak the prompt for Fraimic.")))
                    } else {
                        continuation.resume(returning: pcm)
                    }
                    return
                }
                pcm.append(resampler.convert(buffer))
            }
        }
    }
}

/// Turns any PCM buffers into 16 kHz mono 16-bit samples.
final class PCM16Resampler {
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?

    func convert(_ buffer: AVAudioPCMBuffer) -> Data {
        if inputFormat != buffer.format {
            inputFormat = buffer.format
            converter = AVAudioConverter(from: buffer.format, to: VoiceAudio.format)
        }
        guard let converter, buffer.frameLength > 0 else { return Data() }
        let ratio = VoiceAudio.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 256
        guard let output = AVAudioPCMBuffer(pcmFormat: VoiceAudio.format, frameCapacity: capacity) else { return Data() }
        var supplied = false
        var error: NSError?
        _ = converter.convert(to: output, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, output.frameLength > 0, let samples = output.int16ChannelData else { return Data() }
        return Data(bytes: samples[0], count: Int(output.frameLength) * 2)
    }
}

// MARK: - Fraimic panel previews

extension Spectra6 {
    /// Reads a panel buffer back into colour indices (native panel layout), for a preview of a picture
    /// Fraimic painted. Nil if it's neither panel's size.
    static func unpack(_ data: Data) -> Indexed? {
        let bytes = [UInt8](data)
        func index(_ code: UInt8) -> UInt8 { UInt8(panelCodes.firstIndex(of: code) ?? 1) }
        if bytes.count == standardBufferSize {
            let width = panelWidth, height = panelHeight, half = height / 2
            var pixels = [UInt8](repeating: 1, count: width * height)
            var i = 0
            for (top, bottom) in [(half, height), (0, half)] {
                for x in 0..<width {
                    var y = bottom - 1
                    while y > top {
                        let byte = bytes[i]
                        i += 1
                        pixels[y * width + x] = index(byte >> 4)
                        pixels[(y - 1) * width + x] = index(byte & 0x0F)
                        y -= 2
                    }
                }
            }
            return Indexed(width: width, height: height, pixels: pixels)
        }
        if bytes.count == largeBufferSize {
            let width = largeWidth, height = largeHeight
            let halfRows = height / 2, blockRows = width / 2, blockPixels = 800
            var pixels = [UInt8](repeating: 1, count: width * height)
            var i = 0
            for half in 0..<2 {
                for ic in 0..<4 {
                    let realPixels = ic == 3 ? 160 : blockPixels
                    let start = ic * blockPixels
                    for r in 0..<blockRows {
                        for k in 0..<blockPixels {
                            let byte = bytes[i + k / 2]
                            guard k < realPixels else { continue }
                            let code = k % 2 == 0 ? byte >> 4 : byte & 0x0F
                            let position = start + k
                            let column = 2 * r + position % 2
                            let row = height - 1 - (half * halfRows + position / 2)
                            pixels[row * width + column] = index(code)
                        }
                        i += blockPixels / 2
                    }
                }
            }
            return Indexed(width: width, height: height, pixels: pixels)
        }
        return nil
    }
}
