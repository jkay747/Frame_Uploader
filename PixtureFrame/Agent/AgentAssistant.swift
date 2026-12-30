import AppKit
import Combine
import Foundation
import os

struct AgentSettings: Codable, Equatable {
    /// Listen for the wake phrase while the app is running.
    var listening = false
    var wakePhrase = String(localized: "Hey Frame")
    var provider: AgentProvider = .openAI
    /// The model for each agent, by `AgentProvider` raw value; missing means its default.
    var models: [String: String] = [:]
    var customAddress = ""
    /// The user's town, for weather.
    var place = ""
    var tvID: UUID?
    var frameID: UUID?
    var minutes = 5
    var style: HostCardStyle = .dark
    var playSound = true
    var keepAwake = true

    init() {}

    // Missing keys fall back to the defaults, so settings added later don't lose a saved setup.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AgentSettings()
        listening = try c.decodeIfPresent(Bool.self, forKey: .listening) ?? d.listening
        wakePhrase = try c.decodeIfPresent(String.self, forKey: .wakePhrase) ?? d.wakePhrase
        provider = try c.decodeIfPresent(AgentProvider.self, forKey: .provider) ?? d.provider
        models = try c.decodeIfPresent([String: String].self, forKey: .models) ?? d.models
        customAddress = try c.decodeIfPresent(String.self, forKey: .customAddress) ?? d.customAddress
        place = try c.decodeIfPresent(String.self, forKey: .place) ?? d.place
        tvID = try c.decodeIfPresent(UUID.self, forKey: .tvID)
        frameID = try c.decodeIfPresent(UUID.self, forKey: .frameID)
        minutes = try c.decodeIfPresent(Int.self, forKey: .minutes) ?? d.minutes
        style = try c.decodeIfPresent(HostCardStyle.self, forKey: .style) ?? d.style
        playSound = try c.decodeIfPresent(Bool.self, forKey: .playSound) ?? d.playSound
        keepAwake = try c.decodeIfPresent(Bool.self, forKey: .keepAwake) ?? d.keepAwake
    }
}

/// One question and what came back. Kept in memory only.
struct AgentExchange: Identifiable {
    enum State { case asking, showing, done, failed }

    let id = UUID()
    var question: String
    var agent: String
    var askedAt = Date()
    var state: State = .asking
    var answer: AgentAnswer?
    /// Where it was shown, or what went wrong.
    var note: String?
}

/// "Hey Frame, …" (Pro): hears a question after the wake phrase, asks the agent the user chose, and shows
/// the answer on their frame for a few minutes.
@MainActor
final class AgentAssistant: ObservableObject {
    static let shared = AgentAssistant()

    /// Mirrors "is listening turned on", for the menu bar item and for quitting when the window closes.
    static let onKey = "agentListeningOn"
    private static let settingsKey = "agentSettings"

    @Published var settings: AgentSettings {
        didSet {
            guard settings != oldValue else { return }
            if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: Self.settingsKey) }
            if settings.wakePhrase != oldValue.wakePhrase { listener.stop() }
            updateListening()
        }
    }
    @Published private(set) var exchanges: [AgentExchange] = []
    /// Why listening is on but paused, e.g. Guest mode.
    @Published private(set) var paused: String?

    let listener = WakeWordListener()
    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "agent")
    private var asking: Task<Void, Never>?
    private var watch: Task<Void, Never>?
    private var modeWatch: AnyCancellable?
    private var activity: NSObjectProtocol?
    private var isStarted = false
    /// Something else in the app is using the microphone (AI Art).
    private var microphoneBusy = false

    private init() {
        settings = UserDefaults.standard.data(forKey: Self.settingsKey)
            .flatMap { try? JSONDecoder().decode(AgentSettings.self, from: $0) } ?? AgentSettings()
        listener.onWake = { [weak self] in self?.sound("Tink") }
        listener.onGaveUp = { [weak self] in self?.sound("Pop") }
        listener.onQuestion = { [weak self] in self?.ask($0) }
    }

    /// Call once the main window is up.
    func start(coordinator: UploadCoordinator) {
        AgentDisplay.shared.start(coordinator: coordinator)
        guard !isStarted else { return }
        isStarted = true
        modeWatch = Guests.shared.objectWillChange.sink { [weak self] _ in
            // It can fire just before the mode or the location changes.
            Task { @MainActor in self?.updateListening() }
        }
        updateListening()
        // A microphone that was unplugged, or a permission given since: try again now and then.
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                self?.updateListening()
            }
        }
    }

    // MARK: - Listening

    /// AI Art uses the microphone while the user describes a picture.
    func setMicrophoneBusy(_ busy: Bool) {
        guard busy != microphoneBusy else { return }
        microphoneBusy = busy
        updateListening()
    }

    /// Starts, pauses or stops listening to match the settings, Pro and the mode.
    func updateListening() {
        let on = settings.listening && Premium.isUnlocked
        if UserDefaults.standard.bool(forKey: Self.onKey) != on { UserDefaults.standard.set(on, forKey: Self.onKey) }
        if !on {
            paused = nil
        } else if Guests.shared.mayHaveGuestsHere {
            // Rental guests haven't agreed to a microphone, and Airbnb doesn't allow one that records.
            paused = String(localized: "Paused in Guest mode, so guests are never listened to.")
        } else if microphoneBusy {
            paused = String(localized: "Paused while AI Art uses the microphone.")
        } else {
            paused = WakeTracker.problem(with: settings.wakePhrase)
        }
        let shouldListen = on && isStarted && paused == nil
        if shouldListen, listener.state == .off {
            let phrase = settings.wakePhrase
            Task { await listener.start(phrase: phrase) }
        } else if !shouldListen, listener.state != .off {
            listener.stop()
        }
        let holdAwake = shouldListen && settings.keepAwake
        if holdAwake, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Listening for the wake phrase")
        } else if !holdAwake, let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }

    private func sound(_ name: String) {
        if settings.playSound { NSSound(named: name)?.play() }
    }

    // MARK: - Agent

    private static func keyAccount(_ provider: AgentProvider) -> String { "agent-\(provider.rawValue)-api-key" }

    /// ChatGPT uses the OpenAI key from AI Art, so it's entered once.
    func apiKey(for provider: AgentProvider) -> String {
        provider == .openAI ? AIArtQueue.shared.openAIKey : Keychain.read(Self.keyAccount(provider)) ?? ""
    }

    func setAPIKey(_ value: String, for provider: AgentProvider) {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key != apiKey(for: provider) else { return }
        if provider == .openAI {
            AIArtQueue.shared.openAIKey = key
        } else if key.isEmpty {
            Keychain.delete(Self.keyAccount(provider))
        } else {
            Keychain.write(key, account: Self.keyAccount(provider))
        }
        objectWillChange.send()
    }

    func model(for provider: AgentProvider) -> String {
        let typed = (settings.models[provider.rawValue] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? provider.models.first ?? "" : typed
    }

    var destination: AIArtDestination? {
        get {
            if let id = settings.tvID, TVStore.shared.tv(id) != nil { return .tv(id) }
            if let id = settings.frameID, DisplayStore.shared.display(id) != nil { return .frame(id) }
            return nil
        }
        set {
            var changed = settings
            changed.tvID = nil
            changed.frameID = nil
            switch newValue {
            case .tv(let id): changed.tvID = id
            case .frame(let id): changed.frameID = id
            case nil: break
            }
            settings = changed
        }
    }

    /// What's missing before a question can be asked, or nil.
    var setupProblem: String? {
        switch settings.provider {
        case .custom:
            return AgentClient.chatURL(settings.customAddress) == nil ? String(localized: "Enter your agent's address.") : nil
        default:
            return apiKey(for: settings.provider).isEmpty ? String(localized: "Add your \(settings.provider.shortTitle) API key.") : nil
        }
    }

    /// Asks the agent and shows the answer. A new question replaces one still being answered.
    func ask(_ question: String) {
        let words = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, Premium.isUnlocked else { return }
        asking?.cancel()
        let exchange = AgentExchange(question: words, agent: settings.provider.shortTitle)
        exchanges.insert(exchange, at: 0)
        if exchanges.count > 20 { exchanges.removeLast(exchanges.count - 20) }
        asking = Task { await answer(exchange.id, words) }
    }

    func clearHistory() {
        exchanges.removeAll { $0.state == .done || $0.state == .failed }
    }

    private func answer(_ id: UUID, _ question: String) async {
        let settings = self.settings
        let provider = settings.provider
        do {
            if let setupProblem { throw AgentError.notSetUp(setupProblem) }
            let client = AgentClient(
                provider: provider, model: model(for: provider), apiKey: apiKey(for: provider),
                baseURL: settings.customAddress, place: settings.place,
                send: { request in
                    let (data, response) = try await AIArtHTTP.send(request, service: provider.shortTitle)
                    return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
                }
            )
            let answer = try await client.ask(question)
            try Task.checkCancellation()
            modify(id) { $0.answer = answer; $0.state = .showing }

            guard let destination else {
                modify(id) { $0.state = .done; $0.note = String(localized: "Pick a TV or frame to show answers on.") }
                return
            }
            let time = Date().formatted(date: .omitted, time: .shortened)
            var sites: [String] = []
            for source in answer.sources where !source.site.isEmpty && !sites.contains(source.site) { sites.append(source.site) }
            let card = AgentCard(
                question: question, answer: answer.text,
                footer: ([provider.shortTitle, time] + sites.prefix(3)).joined(separator: "  ·  ")
            )
            do {
                try await AgentDisplay.shared.show(card, style: settings.style, on: destination, minutes: settings.minutes)
                modify(id) { $0.state = .done; $0.note = String(localized: "Shown on \(self.name(of: destination)).") }
            } catch {
                if Task.isCancelled { throw error }
                log.error("Showing an answer failed: \(error.localizedDescription, privacy: .public)")
                modify(id) { $0.state = .done; $0.note = error.localizedDescription }
            }
        } catch {
            if Task.isCancelled {
                modify(id) { $0.state = .failed; $0.note = String(localized: "Replaced by your next question.") }
                return
            }
            log.error("Asking the agent failed: \(error.localizedDescription, privacy: .public)")
            sound("Basso")
            modify(id) { $0.state = .failed; $0.note = error.localizedDescription }
        }
    }

    func name(of destination: AIArtDestination) -> String {
        switch destination {
        case .tv(let id): return TVStore.shared.tv(id)?.name ?? String(localized: "the TV")
        case .frame(let id): return DisplayStore.shared.display(id)?.name ?? String(localized: "the frame")
        }
    }

    private func modify(_ id: UUID, _ change: (inout AgentExchange) -> Void) {
        guard let index = exchanges.firstIndex(where: { $0.id == id }) else { return }
        change(&exchanges[index])
    }
}
