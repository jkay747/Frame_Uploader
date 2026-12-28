import AVFoundation
import Foundation
import Speech

/// Records the user's voice from the Mac's microphone, shows the words as they're heard (Apple's speech
/// recognition, on this Mac where it can), and keeps a 16 kHz mono copy of the recording for Fraimic.
@MainActor
final class VoiceCapture: ObservableObject {
    @Published private(set) var isRecording = false
    /// What's been heard so far.
    @Published private(set) var transcript = ""
    /// 0...1, for the level meter.
    @Published private(set) var level: Float = 0
    @Published var problem: String?

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let recorder = Accumulator()

    /// Starts listening. Asks for the microphone and speech recognition the first time.
    func start() async {
        guard !isRecording else { return }
        problem = nil
        transcript = ""
        // The wake phrase listener gives up the microphone until this recording ends.
        AgentAssistant.shared.setMicrophoneBusy(true)
        defer { if !isRecording { AgentAssistant.shared.setMicrophoneBusy(false) } }
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            problem = String(localized: "PixtureFrame needs the microphone. Allow it in System Settings > Privacy & Security > Microphone.")
            return
        }
        let speechAllowed = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
        let recognizer = SFSpeechRecognizer()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer?.supportsOnDeviceRecognition == true { request.requiresOnDeviceRecognition = true }
        request.addsPunctuation = true

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            problem = String(localized: "No microphone found on this Mac.")
            return
        }
        recorder.reset()
        let recorder = self.recorder
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            request.append(buffer)
            let level = recorder.add(buffer)
            Task { @MainActor in self?.level = level }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            problem = String(localized: "Couldn't start the microphone: \(error.localizedDescription)")
            return
        }
        self.request = request
        if speechAllowed, let recognizer, recognizer.isAvailable {
            task = recognizer.recognitionTask(with: request) { [weak self] result, _ in
                guard let text = result?.bestTranscription.formattedString else { return }
                Task { @MainActor in self?.transcript = text }
            }
        } else if !speechAllowed {
            problem = String(localized: "Speech recognition is off, so the words won't show here. Fraimic can still use the recording. Turn it on in System Settings > Privacy & Security > Speech Recognition.")
        }
        isRecording = true
    }

    /// Stops listening; returns the words heard and the recording as a WAV.
    func stop() async -> (transcript: String, wav: Data?) {
        guard isRecording else { return ("", nil) }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        request?.endAudio()
        isRecording = false
        level = 0
        AgentAssistant.shared.setMicrophoneBusy(false)
        // Let the recogniser finish the last words.
        if task != nil { try? await Task.sleep(for: .milliseconds(700)) }
        task?.cancel()
        task = nil
        request = nil
        let pcm = recorder.take()
        // Less than half a second is a mis-click, not a prompt.
        let wav = pcm.count > Int(VoiceAudio.sampleRate) ? VoiceAudio.wav(pcm) : nil
        return (transcript.trimmingCharacters(in: .whitespacesAndNewlines), wav)
    }

    func cancel() {
        guard isRecording else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        task?.cancel()
        task = nil
        request = nil
        _ = recorder.take()
        isRecording = false
        level = 0
        AgentAssistant.shared.setMicrophoneBusy(false)
        transcript = ""
    }

    /// Collects the recording off the audio thread. Fraimic records up to about a minute; so does this.
    final class Accumulator: @unchecked Sendable {
        private let lock = NSLock()
        private var pcm = Data()
        private let resampler = PCM16Resampler()
        private static let maxBytes = Int(VoiceAudio.sampleRate) * 2 * 60

        func reset() {
            lock.lock(); defer { lock.unlock() }
            pcm = Data()
        }

        /// Adds a buffer and returns its loudness for the meter.
        func add(_ buffer: AVAudioPCMBuffer) -> Float {
            var peak: Float = 0
            if let channel = buffer.floatChannelData?[0] {
                for i in stride(from: 0, to: Int(buffer.frameLength), by: 8) { peak = max(peak, abs(channel[i])) }
            }
            lock.lock(); defer { lock.unlock() }
            if pcm.count < Self.maxBytes { pcm.append(resampler.convert(buffer)) }
            return min(1, peak * 2)
        }

        func take() -> Data {
            lock.lock(); defer { lock.unlock() }
            let out = pcm
            pcm = Data()
            return out
        }
    }
}
