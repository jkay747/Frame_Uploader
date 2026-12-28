import AppKit
import AVFoundation
import Foundation
import os
import Speech

/// Listens on this Mac's microphone for the wake phrase, then for the question after it.
///
/// Speech is turned into words by Apple's recogniser running on this Mac, never on Apple's servers: if the
/// Mac can't do that for its language, listening doesn't start. Nothing is recorded or saved. Only the
/// question said after the wake phrase leaves this class.
@MainActor
final class WakeWordListener: ObservableObject {
    enum State: Equatable {
        case off
        case starting
        /// Waiting for the wake phrase.
        case waiting
        /// Heard the wake phrase; taking down the question.
        case hearing
    }

    @Published private(set) var state: State = .off
    /// The last few words heard, so the user can see how their phrase comes out.
    @Published private(set) var heard = ""
    @Published private(set) var problem: String?

    var onWake: () -> Void = {}
    var onQuestion: (String) -> Void = { _ in }
    var onGaveUp: () -> Void = {}

    private let log = Logger(subsystem: "com.kay2ventures.FrameUploader", category: "wakeword")
    private var engine = AVAudioEngine()
    private let feed = AudioFeed()
    private var recognizer: SFSpeechRecognizer?
    private var task: SFSpeechRecognitionTask?
    private var tracker = WakeTracker(phrase: "")
    private var phrase = ""
    /// Tells callbacks of the current recognition from those of one that was replaced.
    private var generation = 0
    private var taskStarted = Date.distantPast
    private var quickFailures = 0
    private var ticker: Task<Void, Never>?
    private var restart: Task<Void, Never>?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    /// A fresh transcript now and then keeps recognition quick and accurate.
    private static let transcriptAge: TimeInterval = 50

    func start(phrase: String) async {
        stop()
        state = .starting
        let attempt = generation
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            return fail(String(localized: "PixtureFrame needs the microphone to hear the wake phrase. Allow it in System Settings > Privacy & Security > Microphone."), attempt)
        }
        guard await Self.askForSpeech() else {
            return fail(String(localized: "PixtureFrame needs speech recognition to hear the wake phrase. Allow it in System Settings > Privacy & Security > Speech Recognition."), attempt)
        }
        // Turned off, or started again, while macOS was asking.
        guard attempt == generation else { return }
        guard let recognizer = SFSpeechRecognizer(), recognizer.supportsOnDeviceRecognition else {
            return fail(String(localized: "This Mac can't recognise speech in its language without sending it to Apple, so the wake phrase is off. Turning on Dictation in System Settings > Keyboard can download the language."), attempt)
        }
        self.recognizer = recognizer
        self.phrase = phrase
        tracker = WakeTracker(phrase: phrase)
        guard startEngine() else { return }
        watchForChanges()
        state = .waiting
        beginTask()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                self?.tick()
            }
        }
    }

    func stop() {
        generation += 1
        ticker?.cancel()
        ticker = nil
        restart?.cancel()
        restart = nil
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        stopEngine()
        task?.cancel()
        task = nil
        recognizer = nil
        quickFailures = 0
        heard = ""
        problem = nil
        state = .off
    }

    // MARK: - Audio

    private func startEngine() -> Bool {
        // A new engine picks up the microphone that's the default now.
        engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            fail(String(localized: "No microphone found on this Mac. A Mac mini or Mac Studio needs one plugged in."), generation)
            return false
        }
        Self.tap(input, format: format, into: feed)
        engine.prepare()
        do {
            try engine.start()
            return true
        } catch {
            input.removeTap(onBus: 0)
            fail(String(localized: "Couldn't start the microphone: \(error.localizedDescription)"), generation)
            return false
        }
    }

    private func stopEngine() {
        feed.use(nil)
        guard engine.isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    /// Outside the main actor, because the audio thread runs the block.
    nonisolated private static func tap(_ input: AVAudioInputNode, format: AVAudioFormat, into feed: AudioFeed) {
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            feed.append(buffer)
        }
    }

    nonisolated private static func askForSpeech() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
    }

    /// The microphone changed (headphones, a dock) or the Mac woke: start the audio again.
    private func watchForChanges() {
        let workspace = NSWorkspace.shared.notificationCenter
        observers = [
            (.default, NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] note in
                let changed = (note.object as? AVAudioEngine).map(ObjectIdentifier.init)
                Task { @MainActor in
                    // Other parts of the app have audio engines of their own. A changed engine stops itself;
                    // one that's still running needs nothing.
                    guard let self, changed == ObjectIdentifier(self.engine), !self.engine.isRunning else { return }
                    self.restartSoon(after: 0.5, withEngine: true)
                }
            }),
            (workspace, workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.restartSoon(after: 2, withEngine: true) }
            }),
        ]
    }

    // MARK: - Recognition

    private func beginTask() {
        guard let recognizer else { return }
        generation += 1
        let current = generation
        task?.cancel()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        request.addsPunctuation = true
        request.contextualStrings = [phrase]
        feed.use(request)
        taskStarted = Date()
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let ended = error != nil || result?.isFinal == true
            let reason = error?.localizedDescription
            Task { @MainActor in self?.received(text, ended: ended, reason: reason, from: current) }
        }
    }

    private func received(_ text: String?, ended: Bool, reason: String?, from source: Int) {
        guard source == generation, state != .off else { return }
        if let text, !text.isEmpty {
            quickFailures = 0
            problem = nil
            heard = String(text.suffix(80))
            handle(tracker.heard(text, at: Date()))
        }
        guard ended, source == generation else { return }
        // Recognition ends by itself, often after a silence ("No speech detected"): carry on with a new one.
        tracker.recognizerRestarted()
        if Date().timeIntervalSince(taskStarted) < 1.5 { quickFailures += 1 } else { quickFailures = 0 }
        if quickFailures >= 6 {
            problem = reason.map { String(localized: "Speech recognition keeps stopping: \($0). Trying again every 30 seconds.") }
                ?? String(localized: "Speech recognition keeps stopping. Trying again every 30 seconds.")
            log.error("Recognition keeps failing: \(reason ?? "no reason", privacy: .public)")
        }
        restartSoon(after: quickFailures >= 6 ? 30 : 0.2 * Double(1 + quickFailures), withEngine: false)
    }

    private func restartSoon(after seconds: Double, withEngine: Bool) {
        restart?.cancel()
        restart = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.state != .off else { return }
            if withEngine {
                self.tracker.recognizerRestarted()
                self.stopEngine()
                guard self.startEngine() else { return }
            }
            self.beginTask()
        }
    }

    private func tick() {
        let now = Date()
        handle(tracker.tick(at: now))
        if state == .waiting, now.timeIntervalSince(taskStarted) > Self.transcriptAge, tracker.quiet(for: 2, at: now), quickFailures == 0 {
            tracker.recognizerRestarted()
            beginTask()
        }
    }

    private func handle(_ event: WakeTracker.Event?) {
        switch event {
        case nil:
            return
        case .woke:
            state = .hearing
            onWake()
        case .question(let text):
            state = .waiting
            // A new transcript, so this question's wake phrase isn't heard again.
            beginTask()
            onQuestion(text)
        case .gaveUp:
            state = .waiting
            beginTask()
            onGaveUp()
        }
    }

    private func fail(_ text: String, _ attempt: Int) {
        guard attempt == generation else { return }
        stop()
        problem = text
        log.error("Not listening: \(text, privacy: .public)")
    }

    /// Hands microphone audio to whichever recognition is current. Called on the audio thread.
    private final class AudioFeed: @unchecked Sendable {
        private let lock = NSLock()
        private var request: SFSpeechAudioBufferRecognitionRequest?

        func use(_ new: SFSpeechAudioBufferRecognitionRequest?) {
            lock.lock(); defer { lock.unlock() }
            request?.endAudio()
            request = new
        }

        func append(_ buffer: AVAudioPCMBuffer) {
            lock.lock(); defer { lock.unlock() }
            request?.append(buffer)
        }
    }
}
