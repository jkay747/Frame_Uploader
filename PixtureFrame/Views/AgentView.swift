import SwiftUI

/// Sets up the AI agent (Plus): which one, its wake phrase, and the frame its answers go on.
struct AgentView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var assistant = AgentAssistant.shared
    @ObservedObject private var listener = AgentAssistant.shared.listener
    @ObservedObject private var display = AgentDisplay.shared
    @ObservedObject private var displays = DisplayStore.shared
    @ObservedObject private var tvStore = TVStore.shared
    @AppStorage(Premium.guestModeKey, store: .standard) private var unlocked = false

    @State private var key = ""
    @State private var phrase = ""
    @State private var typed = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("AI Agent").font(.title2.bold())
                Text("PLUS")
                    .font(.caption2.bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.tint.opacity(0.2), in: Capsule())
                Spacer()
                Button("Done") { dismiss() }
            }
            .padding()
            Divider()
            if unlocked {
                form
            } else {
                locked
            }
        }
        .frame(width: 640, height: 700)
        .onAppear {
            phrase = assistant.settings.wakePhrase
            key = assistant.apiKey(for: assistant.settings.provider)
            if assistant.destination == nil {
                if let frame = displays.activeFrame, frame.kind.showsOneImage {
                    assistant.destination = .frame(frame.id)
                } else if !tvStore.activeTV.host.isEmpty {
                    assistant.destination = .tv(tvStore.activeTV.id)
                }
            }
        }
        .onDisappear(perform: saveTyped)
        .onChange(of: assistant.settings.provider) { old, new in
            assistant.setAPIKey(key, for: old)
            key = assistant.apiKey(for: new)
        }
    }

    private var locked: some View {
        VStack(spacing: 14) {
            Image(systemName: "waveform.badge.mic").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("Ask out loud, read the answer on your frame")
                .font(.title3.bold())
            Text("Say “Hey Frame” and a question. ChatGPT, Claude, Gemini or your own agent answers, and the answer goes on your Frame TV or another frame for a few minutes.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 460)
            Text("This will be part of PixtureFrame Plus. Purchasing isn't built yet.")
                .font(.callout)
            Button("Unlock for Testing") {
                unlocked = true
                assistant.updateListening()
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var form: some View {
        Form {
            agentSection
            wakeSection
            displaySection
            askSection
            if !assistant.exchanges.isEmpty { historySection }
        }
        .formStyle(.grouped)
    }

    // MARK: - Agent

    private var provider: AgentProvider { assistant.settings.provider }

    private var agentSection: some View {
        Section {
            Picker("Agent", selection: $assistant.settings.provider) {
                ForEach(AgentProvider.allCases) { Text($0.title).tag($0) }
            }
            if provider == .custom {
                TextField("Address", text: $assistant.settings.customAddress, prompt: Text("http://localhost:11434/v1"))
            }
            HStack {
                SecureField(provider == .custom ? "API key (if it needs one)" : "API key", text: $key)
                    .onSubmit { assistant.setAPIKey(key, for: provider) }
                if let page = provider.keyPage {
                    Link("Get a key", destination: page)
                }
            }
            HStack {
                TextField("Model", text: Binding(
                    get: { assistant.settings.models[provider.rawValue] ?? "" },
                    set: { assistant.settings.models[provider.rawValue] = $0 }
                ), prompt: Text(provider.models.first ?? "e.g. llama3.3"))
                if provider.models.count > 1 {
                    Menu("Choose") {
                        ForEach(provider.models, id: \.self) { model in
                            Button(model) { assistant.settings.models[provider.rawValue] = model }
                        }
                    }
                    .fixedSize()
                }
            }
            TextField("Your town (for weather)", text: $assistant.settings.place, prompt: Text("Optional"))
        } header: {
            Text("Agent")
        } footer: {
            Text(provider.note + (provider == .openAI ? " This is the same key AI Art uses." : ""))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Wake phrase

    private var wakeSection: some View {
        Section {
            Toggle("Listen for the wake phrase", isOn: $assistant.settings.listening)
            TextField("Wake phrase", text: $phrase)
                .onSubmit { assistant.settings.wakePhrase = phrase }
            if let problem = WakeTracker.problem(with: phrase) {
                Text(problem).font(.caption).foregroundStyle(.orange)
            }
            if assistant.settings.listening {
                Label(status, systemImage: listener.state == .hearing ? "waveform" : "mic")
                    .foregroundStyle(listener.state == .hearing ? Color.accentColor : .secondary)
                if !listener.heard.isEmpty {
                    LabeledContent("Hearing") {
                        Text(listener.heard).lineLimit(1).truncationMode(.head)
                    }
                }
                if let problem = listener.problem {
                    Text(problem).font(.caption).foregroundStyle(.orange)
                }
            }
            Toggle("Play a sound when it hears you", isOn: $assistant.settings.playSound)
            Toggle("Keep this Mac awake while listening", isOn: $assistant.settings.keepAwake)
        } header: {
            Text("Wake phrase")
        } footer: {
            Text("This Mac's microphone listens while PixtureFrame is running, even with its window closed. Speech is turned into words on this Mac and nothing is recorded. Only the question after the wake phrase goes to your agent. It's always off in Guest mode.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var status: String {
        if let paused = assistant.paused { return paused }
        switch listener.state {
        case .off: return "Not listening."
        case .starting: return "Starting…"
        case .waiting: return "Listening for “\(assistant.settings.wakePhrase)”."
        case .hearing: return "Go ahead…"
        }
    }

    // MARK: - Display

    private var displaySection: some View {
        Section("Show answers") {
            Picker("On", selection: Binding(
                get: { assistant.destination },
                set: { assistant.destination = $0 }
            )) {
                Text("Only in this window").tag(AIArtDestination?.none)
                Section("Frame TVs") {
                    ForEach(tvStore.tvs) { Text($0.name).tag(Optional(AIArtDestination.tv($0.id))) }
                }
                let frames = displays.displays.filter(\.kind.showsOneImage)
                if !frames.isEmpty {
                    Section("Other Frames") {
                        ForEach(frames) { Text($0.name).tag(Optional(AIArtDestination.frame($0.id))) }
                    }
                }
            }
            Picker("For", selection: $assistant.settings.minutes) {
                ForEach([1, 2, 5, 10, 30, 60], id: \.self) { minutes in
                    Text(minutes == 60 ? "1 hour" : minutes == 1 ? "1 minute" : "\(minutes) minutes").tag(minutes)
                }
            }
            Picker("Look", selection: $assistant.settings.style) {
                ForEach(HostCardStyle.allCases) { Text($0.title).tag($0) }
            }
            if display.hasCardUp {
                Button("Take the Answer Down Now") { Task { await display.takeDownAll() } }
            }
        }
    }

    // MARK: - Asking

    private var askSection: some View {
        Section("Try it") {
            HStack {
                TextField("Question", text: $typed, prompt: Text("What's the weather tomorrow?"))
                    .labelsHidden()
                    .onSubmit(ask)
                Button("Ask", action: ask)
                    .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private var historySection: some View {
        Section {
            ForEach(assistant.exchanges) { exchange in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(exchange.question).font(.headline)
                        Spacer()
                        if exchange.state == .asking || exchange.state == .showing { ProgressView().controlSize(.small) }
                        Text(exchange.askedAt, style: .time).font(.caption).foregroundStyle(.secondary)
                    }
                    if let answer = exchange.answer {
                        Text(answer.text).textSelection(.enabled)
                        ForEach(answer.sources.prefix(5), id: \.self) { source in
                            if let url = URL(string: source.url) {
                                Link(source.title, destination: url).font(.caption).lineLimit(1)
                            }
                        }
                    }
                    Text([exchange.agent, exchange.note].compactMap { $0 }.joined(separator: ": "))
                        .font(.caption)
                        .foregroundStyle(exchange.state == .failed ? .red : .secondary)
                }
                .padding(.vertical, 2)
            }
        } header: {
            HStack {
                Text("Recent answers")
                Spacer()
                Button("Clear") { assistant.clearHistory() }
                    .buttonStyle(.link)
            }
        } footer: {
            Text("Kept until PixtureFrame quits.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func ask() {
        saveTyped()
        assistant.ask(typed)
        typed = ""
    }

    /// The key and wake phrase are saved on Return, and here for someone who doesn't press it.
    private func saveTyped() {
        assistant.setAPIKey(key, for: provider)
        if WakeTracker.problem(with: phrase) == nil { assistant.settings.wakePhrase = phrase }
    }
}
