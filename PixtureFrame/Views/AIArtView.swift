import AppKit
import SwiftUI

/// Say or type ideas for pictures; each one joins a queue that OpenAI or Fraimic paints, one after
/// another, and goes to the chosen frame.
struct AIArtView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var queue = AIArtQueue.shared
    @ObservedObject private var displays = DisplayStore.shared
    @ObservedObject private var tvStore = TVStore.shared
    @StateObject private var voice = VoiceCapture()

    @State private var typed = ""
    @State private var showingSettings = false
    @State private var openAIKey = ""
    @State private var deviceKey = ""
    @State private var userID = ""
    /// The picture open in the big preview.
    @State private var previewID: UUID?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            composer
                .padding(16)
            Divider()
            list
            Divider()
            footer
        }
        .frame(minWidth: 720, idealWidth: 820, minHeight: 600, idealHeight: 720)
        .onAppear {
            if queue.destination == nil {
                if let frameID = displays.activeFrameID ?? displays.displays.first(where: { $0.kind == .fraimic })?.id {
                    queue.destination = .frame(frameID)
                } else if !tvStore.tvs.isEmpty {
                    queue.destination = .tv(tvStore.activeTV.id)
                }
            }
            loadKeys()
            showingSettings = queue.setupProblem != nil && queue.selectedFrame != nil
        }
        .onChange(of: queue.destination) { _, _ in loadKeys() }
        .onChange(of: queue.justFinished) { _, id in
            // A new picture is ready: open it big, unless another is already open.
            guard let id, previewID == nil else { return }
            previewID = id
            queue.justFinished = nil
        }
        .sheet(item: Binding(
            get: { previewID.map(PreviewTarget.init) },
            set: { previewID = $0?.id }
        )) { target in
            AIArtPreviewView(itemID: target.id, queue: queue)
        }
        .onDisappear { voice.cancel() }
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Curate Generative AI Art", systemImage: "wand.and.stars")
                    .font(.title2.weight(.semibold))
                Spacer()
                if queue.isWorking {
                    ProgressView().controlSize(.small)
                    Text("Painting…").foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 16) {
                Picker("Send to", selection: $queue.destination) {
                    if tvStore.tvs.isEmpty && displays.displays.isEmpty { Text("No TVs or frames yet").tag(AIArtDestination?.none) }
                    if !tvStore.tvs.isEmpty {
                        Section("Frame TVs") {
                            ForEach(tvStore.tvs) { tv in
                                Text(tv.name).tag(Optional(AIArtDestination.tv(tv.id)))
                            }
                        }
                    }
                    if !displays.displays.isEmpty {
                        Section("Other Frames") {
                            ForEach(displays.displays) { frame in
                                Text(frame.name).tag(Optional(AIArtDestination.frame(frame.id)))
                            }
                        }
                    }
                }
                .frame(maxWidth: 260)
                Picker("Painted by", selection: $queue.settings.provider) {
                    ForEach(AIArtProvider.allCases) { Text($0.title).tag($0) }
                }
                .frame(maxWidth: 280)
            }
            HStack(spacing: 16) {
                Picker("Style", selection: $queue.settings.style) {
                    ForEach(AIArtStyle.allCases) { Text($0.title).tag($0) }
                }
                .frame(maxWidth: 260)
                Picker("When ready", selection: $queue.settings.delivery) {
                    ForEach(AIArtDelivery.allCases) { Text($0.title).tag($0) }
                }
                .frame(maxWidth: 340)
            }
            if let problem = queue.setupProblem {
                Label(problem, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
            }
        }
        .padding(16)
    }

    // MARK: - Composer

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button(action: toggleRecording) {
                    ZStack {
                        Circle()
                            .fill(voice.isRecording ? Color.red : Color.accentColor)
                            .frame(width: 52, height: 52)
                            .scaleEffect(voice.isRecording ? 1 + CGFloat(voice.level) * 0.25 : 1)
                            .animation(.easeOut(duration: 0.1), value: voice.level)
                        Image(systemName: voice.isRecording ? "stop.fill" : "mic.fill")
                            .font(.title2)
                            .foregroundStyle(.white)
                    }
                }
                .buttonStyle(.plain)
                .help(voice.isRecording ? "Stop and add this picture to the queue" : "Say what to paint")
                .disabled(queue.setupProblem != nil && !voice.isRecording)

                VStack(alignment: .leading, spacing: 6) {
                    if voice.isRecording {
                        Text(voice.transcript.isEmpty ? String(localized: "Listening… describe a picture, then press stop.") : voice.transcript)
                            .foregroundStyle(voice.transcript.isEmpty ? .secondary : .primary)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    } else {
                        HStack {
                            TextField("Describe a picture, e.g. a lighthouse at dusk in a storm", text: $typed, axis: .vertical)
                                .lineLimit(1...3)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit(addTyped)
                            Button("Add to Queue", action: addTyped)
                                .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty || queue.setupProblem != nil)
                                .keyboardShortcut(.return, modifiers: .command)
                        }
                    }
                    Text(queue.settings.provider == .fraimicCredits ? "Type a description or press the mic. Typed text is read aloud to Fraimic, which only takes speech. Each picture joins the queue and is painted in turn." : "Type a description or press the mic. Each picture joins the queue and is painted in turn, so you can keep going.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let problem = voice.problem {
                Text(problem).font(.caption).foregroundStyle(.orange)
            }
        }
    }

    // MARK: - Queue list

    private var list: some View {
        Group {
            if queue.items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "paintpalette")
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(.secondary)
                    Text("Nothing in the queue yet")
                        .font(.headline)
                    Text("Say or type a few ideas. They're painted one after another and sent to your frame.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(queue.items) { item in
                        AIArtRow(item: item, queue: queue) { previewID = item.id }
                    }
                }
                .listStyle(.inset)
            }
        }
        .frame(maxHeight: .infinity)
    }

    // MARK: - Footer and settings

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            DisclosureGroup("Settings", isExpanded: $showingSettings) {
                settingsForm
                    .padding(.top, 6)
            }
            HStack {
                Button("Clear Sent") { queue.clearSent() }
                    .disabled(!queue.items.contains { $0.state == .sent })
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
    }

    @ViewBuilder
    private var settingsForm: some View {
        Form {
            Section("OpenAI") {
                SecureField("API key", text: $openAIKey, prompt: Text("sk-…"))
                    .onSubmit { queue.openAIKey = openAIKey }
                    .onChange(of: openAIKey) { _, value in queue.openAIKey = value }
                HStack {
                    TextField("Model", text: $queue.settings.openAIModel)
                        .frame(maxWidth: 220)
                    Picker("Quality", selection: $queue.settings.openAIQuality) {
                        Text("Low").tag("low")
                        Text("Medium").tag("medium")
                        Text("High").tag("high")
                    }
                    .frame(maxWidth: 200)
                }
                Text("Pictures are billed to your OpenAI account, about 4 to 17 cents each depending on quality. Create a key at platform.openai.com.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let frame = queue.selectedFrame, frame.kind == .fraimic {
                Section("Fraimic credits for \(frame.name)") {
                    SecureField("Device key", text: $deviceKey)
                        .onChange(of: deviceKey) { _, value in queue.setFraimicDeviceKey(value, for: frame.id) }
                    TextField("Account user ID (optional)", text: $userID)
                        .onChange(of: userID) { _, value in
                            queue.settings.fraimicUserIDs[frame.id.uuidString] = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    Text("Uses your Fraimic account's AI credits, the same as speaking to the frame. The device key is on the frame's sticker or QR code, or Fraimic support can give it to you. This uses Fraimic's voice service the way the frame does; Fraimic doesn't publish it, so it may stop working if they change it. Typed prompts are read aloud by this Mac for Fraimic to hear.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxHeight: 340)
    }

    // MARK: - Actions

    private func loadKeys() {
        openAIKey = queue.openAIKey
        if let frame = queue.selectedFrame {
            deviceKey = queue.fraimicDeviceKey(for: frame.id)
            userID = queue.settings.fraimicUserIDs[frame.id.uuidString] ?? ""
        } else {
            deviceKey = ""
            userID = ""
        }
    }

    private func toggleRecording() {
        Task {
            if voice.isRecording {
                let result = await voice.stop()
                // OpenAI needs words; Fraimic can work from the recording alone.
                if !result.transcript.isEmpty || (queue.settings.provider == .fraimicCredits && result.wav != nil) {
                    queue.enqueue(prompt: result.transcript, recording: result.wav)
                } else if voice.problem == nil {
                    voice.problem = String(localized: "Didn't catch that. Try again a little closer to the Mac, or type it.")
                }
            } else {
                await voice.start()
            }
        }
    }

    private func addTyped() {
        let words = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, queue.setupProblem == nil else { return }
        queue.enqueue(prompt: words, recording: nil)
        typed = ""
    }
}

/// One picture in the queue: its words, preview, state and actions.
private struct PreviewTarget: Identifiable {
    let id: UUID
}

private struct AIArtRow: View {
    let item: AIArtItem
    @ObservedObject var queue: AIArtQueue
    let onPreview: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            preview
            VStack(alignment: .leading, spacing: 4) {
                Text(item.prompt)
                    .font(.body)
                    .lineLimit(3)
                HStack(spacing: 6) {
                    stateBadge
                    Text(detailLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let message = item.message {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(item.state == .failed ? .red : .secondary)
                }
                actions
                    .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }

    private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.secondary.opacity(0.12))
            if let image = queue.thumbnail(for: item) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else if item.state == .generating {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: item.hasRecording ? "waveform" : "text.quote")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: item.portrait ? 96 : 170, height: item.portrait ? 170 : 96)
        .contentShape(Rectangle())
        .onTapGesture { if item.hasImage { onPreview() } }
        .help(item.hasImage ? "Click to see it big" : "")
    }

    private var detailLine: String {
        var parts = [item.provider.shortTitle]
        if item.style != .none { parts.append(item.style.title) }
        if let frame = item.frameID.flatMap({ DisplayStore.shared.display($0) }) { parts.append(frame.name) }
        if let tv = item.tvID.flatMap({ TVStore.shared.tv($0) }) { parts.append(tv.name) }
        parts.append(item.createdAt.formatted(date: .omitted, time: .shortened))
        return parts.joined(separator: " · ")
    }

    private var stateBadge: some View {
        let (text, color): (String, Color) = {
            switch item.state {
            case .queued: return (String(localized: "Queued"), .secondary)
            case .generating: return (String(localized: "Painting"), .blue)
            case .ready: return (String(localized: "Ready"), .green)
            case .sending: return (String(localized: "Sending"), .blue)
            case .sent: return (String(localized: "Sent"), .green)
            case .failed: return (String(localized: "Failed"), .red)
            }
        }()
        return Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 8) {
            if item.hasImage { Button("Preview", action: onPreview) }
            switch item.state {
            case .ready:
                Button("Show Now") { queue.send(item.id, show: true) }
                Button(item.tvID == nil ? "Add to Rotation" : "Add to My Photos") { queue.send(item.id, show: false) }
                Button("Paint Again") { queue.regenerate(item.id) }
            case .sent:
                if item.remoteID != nil { Button("Show Again") { queue.showAgain(item.id) } }
                Button("Paint Again") { queue.regenerate(item.id) }
            case .failed:
                Button("Try Again") { queue.retry(item.id) }
            case .queued, .generating, .sending:
                EmptyView()
            }
            if item.state != .generating && item.state != .sending {
                Button(role: .destructive) { queue.remove(item.id) } label: { Text("Delete") }
            }
        }
        .controlSize(.small)
    }
}

/// A painted picture, big: as painted, and as the frame will show it.
struct AIArtPreviewView: View {
    let itemID: UUID
    @ObservedObject var queue: AIArtQueue
    @Environment(\.dismiss) private var dismiss

    @State private var onFrame = true
    @State private var framePicture: NSImage?
    @State private var loadingFrame = false

    private var item: AIArtItem? { queue.items.first { $0.id == itemID } }

    var body: some View {
        VStack(spacing: 12) {
            if let item {
                HStack(alignment: .firstTextBaseline) {
                    Text(item.prompt)
                        .font(.title3.weight(.semibold))
                        .lineLimit(3)
                    Spacer()
                    if canShowFrameView(item) {
                        Picker("", selection: $onFrame) {
                            Text("On the frame").tag(true)
                            Text("As painted").tag(false)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 230)
                    }
                }
                picture(for: item)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let message = item.message {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(item.state == .failed ? .red : .secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Button("Delete", role: .destructive) {
                        queue.remove(item.id)
                        dismiss()
                    }
                    .disabled(item.state == .generating || item.state == .sending)
                    Button("Paint Again") {
                        queue.regenerate(item.id)
                        dismiss()
                    }
                    .disabled(item.state == .generating || item.state == .sending)
                    Spacer()
                    if item.state == .ready {
                        Button(item.tvID == nil ? "Add to Rotation" : "Add to My Photos") { queue.send(item.id, show: false) }
                        Button("Show Now") { queue.send(item.id, show: true) }
                            .keyboardShortcut(.defaultAction)
                    } else if item.state == .sent, item.remoteID != nil {
                        Button("Show Again") { queue.showAgain(item.id) }
                    } else if item.state == .sending {
                        ProgressView().controlSize(.small)
                        Text("Sending…").foregroundStyle(.secondary)
                    }
                    Button("Close") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            } else {
                Text("This picture was deleted.")
                Button("Close") { dismiss() }
            }
        }
        .padding(16)
        .frame(minWidth: 760, idealWidth: 960, minHeight: 600, idealHeight: 760)
        .task(id: itemID) { await loadFramePicture() }
    }

    private func canShowFrameView(_ item: AIArtItem) -> Bool {
        item.frameID != nil && !item.hasPanel
    }

    @ViewBuilder
    private func picture(for item: AIArtItem) -> some View {
        let showFrame = canShowFrameView(item) && onFrame
        if showFrame, let framePicture {
            Image(nsImage: framePicture)
                .resizable()
                .interpolation(.none)
                .scaledToFit()
                .shadow(radius: 4)
        } else if showFrame, loadingFrame {
            ProgressView("Drawing it for the frame…")
        } else if let image = queue.thumbnail(for: item) {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .shadow(radius: 4)
        } else {
            Text("No picture yet.").foregroundStyle(.secondary)
        }
    }

    private func loadFramePicture() async {
        guard let item, canShowFrameView(item) else { return }
        loadingFrame = true
        framePicture = await queue.framePreview(for: item)
        loadingFrame = false
    }
}
