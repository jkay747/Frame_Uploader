import AppKit
import Foundation
import os

/// The AI Art queue: prompts said or typed by the user, painted one after another by OpenAI or by
/// Fraimic (with its AI credits), then sent to a frame. Kept in Application Support/…/AIArt.
@MainActor
final class AIArtQueue: ObservableObject {
    static let shared = AIArtQueue()

    struct Settings: Codable, Equatable {
        var frameID: UUID?
        /// Set when the destination is a Samsung Frame TV (then `frameID` is nil).
        var tvID: UUID?
        var provider: AIArtProvider = .openAI
        var style: AIArtStyle = .none
        var delivery: AIArtDelivery = .addToRotation
        var openAIModel = "gpt-image-2"
        var openAIQuality = "medium"
        /// Fraimic account user IDs by frame, when the user has one. Device keys are in the Keychain.
        var fraimicUserIDs: [String: String] = [:]
    }

    @Published private(set) var items: [AIArtItem] = []
    @Published var settings = Settings() {
        didSet { if settings != oldValue { save() } }
    }
    @Published private(set) var isWorking = false
    /// The picture that just finished painting, so the window can open its preview.
    @Published var justFinished: UUID?

    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "aiart")
    private let directory: URL
    private var worker: Task<Void, Never>?

    private init() {
        directory = AppSupport.directory.appendingPathComponent("AIArt", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        load()
    }

    // MARK: - Files

    func recordingURL(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).wav") }
    func imageURL(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).png") }
    func panelURL(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).bin") }

    func thumbnail(for item: AIArtItem) -> NSImage? {
        guard item.hasImage else { return nil }
        return NSImage(contentsOf: imageURL(item.id))
    }

    /// The picture as the frame will show it: dithered to the Fraimic's six inks, or cropped to
    /// another frame's shape. Nil for a Samsung TV (it shows the picture as painted) or if it can't be drawn.
    func framePreview(for item: AIArtItem) async -> NSImage? {
        guard item.hasImage, let frameID = item.frameID, let frame = DisplayStore.shared.display(frameID) else { return nil }
        let url = imageURL(item.id)
        if item.hasPanel { return NSImage(contentsOf: url) }
        let spec = frame.renderSpec
        let drawn: CGImage? = await Task.detached(priority: .userInitiated) {
            guard let image = try? ImageLoader.image(from: url, maxPixelSize: 2048) else { return nil }
            return try? PhotoProcessor.shared.makeDisplayPreview(from: image, spec: spec, maxSide: 1200)
        }.value
        return drawn.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
    }

    // MARK: - Keys

    private static let openAIAccount = "openai-api-key"
    private static func fraimicAccount(_ displayID: UUID) -> String { "fraimic-device-key-\(displayID.uuidString)" }

    var openAIKey: String {
        get { Keychain.read(Self.openAIAccount) ?? "" }
        set {
            let key = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if key.isEmpty { Keychain.delete(Self.openAIAccount) } else { Keychain.write(key, account: Self.openAIAccount) }
            objectWillChange.send()
        }
    }

    func fraimicDeviceKey(for displayID: UUID) -> String {
        Keychain.read(Self.fraimicAccount(displayID)) ?? ""
    }

    func setFraimicDeviceKey(_ value: String, for displayID: UUID) {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty { Keychain.delete(Self.fraimicAccount(displayID)) } else { Keychain.write(key, account: Self.fraimicAccount(displayID)) }
        objectWillChange.send()
    }

    // MARK: - Frames

    var selectedFrame: SavedDisplay? {
        guard settings.tvID == nil else { return nil }
        return settings.frameID.flatMap { DisplayStore.shared.display($0) }
    }

    var selectedTV: FrameTV? {
        settings.tvID.flatMap { TVStore.shared.tv($0) }
    }

    /// Where new pictures go, for the window's picker.
    var destination: AIArtDestination? {
        get {
            if let tv = selectedTV { return .tv(tv.id) }
            return selectedFrame.map { .frame($0.id) }
        }
        set {
            switch newValue {
            case .tv(let id):
                settings.tvID = id
            case .frame(let id):
                settings.tvID = nil
                settings.frameID = id
            case nil:
                settings.tvID = nil
                settings.frameID = nil
            }
        }
    }

    /// Why the current settings can't paint yet, or nil when they can.
    var setupProblem: String? {
        if let tv = selectedTV {
            if settings.provider == .fraimicCredits {
                return String(localized: "Fraimic credits only paint for a Fraimic canvas. Switch to OpenAI for \(tv.name).")
            }
            if tv.host.isEmpty { return String(localized: "\(tv.name) isn't set up yet. Use Find My TV in the main window first.") }
            return openAIKey.isEmpty ? String(localized: "Add your OpenAI API key in Settings below.") : nil
        }
        guard let frame = selectedFrame else { return String(localized: "Pick a TV or frame first.") }
        switch settings.provider {
        case .openAI:
            if openAIKey.isEmpty { return String(localized: "Add your OpenAI API key in Settings below.") }
        case .fraimicCredits:
            if frame.kind != .fraimic { return String(localized: "Fraimic credits only paint for a Fraimic canvas. Pick a Fraimic, or switch to OpenAI.") }
            if fraimicDeviceKey(for: frame.id).isEmpty { return String(localized: "Add \(frame.name)'s device key in Settings below.") }
        }
        return nil
    }

    // MARK: - Queue

    /// Adds a prompt to the queue. `recording` is the user's voice, used as-is by Fraimic.
    func enqueue(prompt: String, recording: Data?) {
        let words = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty || recording != nil else { return }
        var item = AIArtItem(prompt: words.isEmpty ? String(localized: "(voice recording)") : words, style: settings.style, provider: settings.provider)
        if let tv = selectedTV {
            // The Frame TV hangs landscape; the TV path fits other shapes on a blurred background.
            item.tvID = tv.id
        } else if let frame = selectedFrame {
            item.frameID = frame.id
            item.portrait = frame.resolvedOrientation.isPortrait
        } else {
            return
        }
        if let recording {
            try? recording.write(to: recordingURL(item.id), options: .atomic)
            item.hasRecording = true
        }
        items.insert(item, at: 0)
        save()
        startWorker()
    }

    func retry(_ id: UUID) {
        modify(id) {
            $0.state = $0.hasImage ? .ready : .queued
            $0.message = nil
        }
        startWorker()
    }

    /// Paints it again with the same words.
    func regenerate(_ id: UUID) {
        modify(id) {
            $0.state = .queued
            $0.message = nil
            $0.hasImage = false
            $0.hasPanel = false
            $0.remoteID = nil
            $0.sentAt = nil
        }
        try? FileManager.default.removeItem(at: imageURL(id))
        try? FileManager.default.removeItem(at: panelURL(id))
        startWorker()
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        for url in [recordingURL(id), imageURL(id), panelURL(id)] { try? FileManager.default.removeItem(at: url) }
        save()
    }

    func clearSent() {
        for item in items where item.state == .sent { remove(item.id) }
    }

    /// Sends a ready picture to its frame; `show` puts it on screen now (or at the frame's next wake).
    func send(_ id: UUID, show: Bool) {
        guard let item = items.first(where: { $0.id == id }), item.hasImage else { return }
        Task { await deliver(item, show: show) }
    }

    private func startWorker() {
        guard worker == nil else { return }
        worker = Task { [weak self] in
            await self?.runQueue()
            self?.worker = nil
        }
    }

    private func runQueue() async {
        isWorking = true
        defer { isWorking = false }
        while let next = items.last(where: { $0.state == .queued }) {
            modify(next.id) { $0.state = .generating; $0.message = nil }
            do {
                try await generate(next)
                modify(next.id) { $0.state = .ready }
                justFinished = next.id
                if settings.delivery != .wait, let ready = items.first(where: { $0.id == next.id }) {
                    await deliver(ready, show: settings.delivery == .showNow)
                }
            } catch {
                log.error("AI art failed: \(error.localizedDescription, privacy: .public)")
                modify(next.id) { $0.state = .failed; $0.message = error.localizedDescription }
            }
        }
    }

    private func generate(_ item: AIArtItem) async throws {
        let frame = item.frameID.flatMap { DisplayStore.shared.display($0) }
        let tv = item.tvID.flatMap { TVStore.shared.tv($0) }
        guard frame != nil || tv != nil else {
            throw AIArtError.notSetUp(String(localized: "Its TV or frame was removed. Pick another and add the prompt again."))
        }
        switch item.provider {
        case .openAI:
            let client = OpenAIImageClient(apiKey: openAIKey, model: settings.openAIModel, quality: settings.openAIQuality)
            var prompt = item.style.apply(to: item.prompt)
            if frame?.kind == .fraimic {
                // Six inks and no greys: strong shapes and contrast survive the dithering best.
                prompt += ". Wall art for a six-colour E Ink frame: strong composition, clear shapes, good contrast."
            }
            let png = try await client.generate(prompt: prompt, portrait: item.portrait)
            try png.write(to: imageURL(item.id), options: .atomic)
            modify(item.id) { $0.hasImage = true }

        case .fraimicCredits:
            guard let frame, frame.kind == .fraimic else {
                throw AIArtError.notSetUp(String(localized: "Fraimic credits only paint for a Fraimic canvas."))
            }
            let deviceKey = fraimicDeviceKey(for: frame.id)
            let userID = settings.fraimicUserIDs[frame.id.uuidString] ?? ""
            // Fraimic listens rather than reads: the user's own voice when there is a recording, with
            // the style spoken after it; a typed prompt is spoken by this Mac.
            var pcm = Data()
            if item.hasRecording, let wav = try? Data(contentsOf: recordingURL(item.id)) {
                pcm = VoiceAudio.pcm(fromWAV: wav)
                if item.style != .none {
                    pcm.append(VoiceAudio.silence(0.4))
                    pcm.append(try await VoiceAudio.speak(item.style.phrase))
                }
            } else {
                pcm = try await VoiceAudio.speak(item.style.apply(to: item.prompt))
            }
            pcm.append(VoiceAudio.silence(0.3))
            let client = FraimicVoiceArtClient(deviceKey: deviceKey, userID: userID)
            let panel = try await client.generate(recording: VoiceAudio.wav(pcm), portrait: item.portrait)

            // The picture comes back as the frame's own panel buffer. Check it's for this canvas.
            let current = await DisplayStore.shared.refreshFraimicModel(frame.id) ?? frame
            let wanted = current.fraimicModel == .large ? Spectra6.largeBufferSize : Spectra6.standardBufferSize
            guard panel.count == wanted, let indexed = Spectra6.unpack(panel) else {
                throw AIArtError.rejected(String(localized: "Fraimic sent a picture for a different canvas (\(panel.count) bytes). Check the frame is the right model in Other Frames."))
            }
            try panel.write(to: panelURL(item.id), options: .atomic)
            var rotation = 0
            if case .spectra6(let degrees) = current.renderSpec.format { rotation = degrees }
            let upright = Spectra6.rotate(indexed, clockwise: (360 - rotation) % 360)
            let preview = try PhotoProcessor.shared.pngData(try Spectra6.previewImage(upright))
            try preview.write(to: imageURL(item.id), options: .atomic)
            modify(item.id) { $0.hasImage = true; $0.hasPanel = true }
        }
    }

    private func deliver(_ item: AIArtItem, show: Bool) async {
        if let tvID = item.tvID {
            await deliverToTV(item, tvID: tvID, show: show)
            return
        }
        let store = DisplayStore.shared
        guard let frameID = item.frameID, let listed = store.display(frameID) else {
            modify(item.id) { $0.state = .failed; $0.message = String(localized: "Its frame was removed.") }
            return
        }
        modify(item.id) { $0.state = .sending; $0.message = nil }
        let name = String(localized: "AI: ") + String(item.prompt.prefix(60))
        do {
            let frame = listed.kind == .fraimic ? (await store.refreshFraimicModel(frameID) ?? listed) : listed
            let target = store.makeTarget(for: frame)
            try await target.prepare()
            let remoteID: String
            var picture: Data?
            let fingerprint = "aiart-\(item.id.uuidString)-\(target.renderSpec.key)"
            if item.hasPanel, frame.kind == .fraimic {
                // Fraimic already drew it for the panel: store it as is.
                let panel = try Data(contentsOf: panelURL(item.id))
                remoteID = UUID().uuidString
                try panel.write(to: FraimicLibrary.bufferURL(for: frame.id, item: remoteID), options: .atomic)
                try Data(contentsOf: imageURL(item.id)).write(to: FraimicLibrary.previewURL(for: frame.id, item: remoteID), options: .atomic)
            } else {
                let png = try Data(contentsOf: imageURL(item.id))
                let spec = target.renderSpec
                let rendered = try await Task.detached(priority: .userInitiated) {
                    try PhotoProcessor.shared.makeImage(from: png, spec: spec)
                }.value
                remoteID = try await target.send(rendered, name: name)
                picture = rendered.viewable
            }
            await target.finish()
            store.addRecords([DisplaySendRecord(remoteID: remoteID, fingerprint: fingerprint, name: name, sentAt: Date())], for: frame.id, pictures: picture.map { [remoteID: $0] } ?? [:])
            modify(item.id) { $0.remoteID = remoteID; $0.sentAt = Date(); $0.state = .sent }

            // One-picture frames: show it now, or let the rotation reach it. A frame with rotation off
            // and nothing on screen would never show it, so that case shows it too.
            if frame.kind.showsOneImage {
                let rotates = (frame.rotationMinutes ?? 0) > 0
                if show || (!rotates && frame.currentItemID == nil) {
                    let shown = await store.show(remoteID, on: frame.id)
                    modify(item.id) {
                        $0.message = shown ? String(localized: "On \(frame.name) now.") : store.statusLines[frame.id]
                    }
                } else if !rotates {
                    modify(item.id) { $0.message = String(localized: "Added to \(frame.name). Its rotation is off, so press Show to put it up.") }
                } else {
                    modify(item.id) { $0.message = String(localized: "Added to \(frame.name)'s rotation.") }
                }
            } else {
                modify(item.id) { $0.message = String(localized: "Sent to \(frame.destinationLabel).") }
            }
        } catch {
            log.error("Sending AI art failed: \(error.localizedDescription, privacy: .public)")
            modify(item.id) { $0.state = .failed; $0.message = error.localizedDescription }
        }
    }

    /// Uploads to a Samsung Frame TV's My Photos, with the TV's own mat setting, like the main window.
    private func deliverToTV(_ item: AIArtItem, tvID: UUID, show: Bool) async {
        guard let tv = TVStore.shared.tv(tvID) else {
            modify(item.id) { $0.state = .failed; $0.message = String(localized: "Its TV was removed.") }
            return
        }
        modify(item.id) { $0.state = .sending; $0.message = String(localized: "Connecting to \(tv.name)…") }
        let options = UploadOptions.current(for: tv)
        let name = String(localized: "AI: ") + String(item.prompt.prefix(60))
        let target = SamsungFrameTarget(tvID: tvID)
        let spec = target.renderSpec
        do {
            let png = try Data(contentsOf: imageURL(item.id))
            let image = try await Task.detached(priority: .userInitiated) {
                try PhotoProcessor.shared.makeImage(from: png, spec: spec)
            }.value
            try await target.prepare { [weak self] text in
                self?.modify(item.id) { $0.message = text }
            }
            var matteID = options.matteID
            let contentID: String
            do {
                contentID = try await target.send(image, matteID: matteID)
            } catch FrameTVError.tvError("send_image", _) where matteID != "none" {
                // The TV refused the mat: send it full screen instead.
                matteID = "none"
                contentID = try await target.send(image, matteID: matteID)
            }
            UploadRegistry.shared.add(UploadRecord(
                contentID: contentID,
                fingerprint: "aiart-\(item.id.uuidString)",
                sourceFingerprint: nil,
                matteID: matteID,
                sourceName: name,
                uploadedAt: Date()
            ), for: options.tvKey)
            var message = String(localized: "Added to \(tv.name)'s My Photos.")
            if show {
                do {
                    try await target.show(contentID)
                    message = String(localized: "On \(tv.name) now (in Art Mode).")
                } catch {
                    message = String(localized: "Added to \(tv.name)'s My Photos, but it couldn't be put on screen: \(error.localizedDescription)")
                }
            }
            await target.finish()
            modify(item.id) { $0.remoteID = contentID; $0.sentAt = Date(); $0.state = .sent; $0.message = message }
        } catch {
            await target.finish()
            log.error("Sending AI art to the TV failed: \(error.localizedDescription, privacy: .public)")
            modify(item.id) { $0.state = .failed; $0.message = error.localizedDescription }
        }
    }

    /// Puts an already-sent picture back on screen.
    func showAgain(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }), let remote = item.remoteID else { return }
        if let tvID = item.tvID {
            Task {
                do {
                    let target = SamsungFrameTarget(tvID: tvID)
                    try await target.prepare()
                    try await target.show(remote)
                    await target.finish()
                    modify(id) { $0.message = String(localized: "On the TV now (in Art Mode).") }
                } catch {
                    modify(id) { $0.message = String(localized: "Couldn't show it: \(error.localizedDescription)") }
                }
            }
            return
        }
        guard let frameID = item.frameID else { return }
        Task {
            let shown = await DisplayStore.shared.show(remote, on: frameID)
            modify(id) { $0.message = shown ? String(localized: "On the frame now.") : DisplayStore.shared.statusLines[frameID] }
        }
    }

    private func modify(_ id: UUID, _ change: (inout AIArtItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
        save()
    }

    // MARK: - Saving

    private struct Saved: Codable {
        var items: [AIArtItem]
        var settings: AIArtQueue.Settings
    }

    private var fileURL: URL { directory.appendingPathComponent("queue.json") }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        settings = saved.settings
        // Work cut short when the app quit: paint or send it again.
        items = saved.items.map { item in
            var item = item
            if item.state == .generating { item.state = .queued }
            if item.state == .sending { item.state = .ready }
            return item
        }
        if items.contains(where: { $0.state == .queued }) {
            DispatchQueue.main.async { [weak self] in self?.startWorker() }
        }
    }

    private func save() {
        do {
            let data = try JSONEncoder().encode(Saved(items: items, settings: settings))
            try data.write(to: fileURL, options: .atomic)
        } catch {
            log.error("Saving the AI art queue failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
