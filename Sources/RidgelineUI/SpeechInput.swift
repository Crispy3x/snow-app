#if canImport(SwiftUI) && canImport(Speech) && os(iOS)
import Foundation
import AVFoundation
import Speech
import Observation

/// Tap to talk: turns speech into text for Bob, the assistant. The words appear in the message box so they can be checked
/// before sending. It uses on-device recognition when the phone supports it, so audio stays on the phone.
@MainActor @Observable
final class SpeechInput {
    private(set) var isListening = false
    private(set) var transcript = ""
    private(set) var problem: String?
    /// How loud the microphone is right now, 0 to 1, for the bars in the message bar while listening.
    private(set) var level: Double = 0
    @ObservationIgnored private let recognizer = SFSpeechRecognizer(locale: Locale.current)
    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private var request: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var task: SFSpeechRecognitionTask?

    func toggle() async {
        if isListening { stop() } else { await start() }
    }

    func start() async {
        problem = nil
        transcript = ""
        guard let recognizer, recognizer.isAvailable else { problem = "Speech is not available right now."; return }
        let speech = await withCheckedContinuation { (c: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
        }
        guard speech == .authorized else { problem = "Allow Speech Recognition for this app in Settings to talk to Bob."; return }
        guard await AVAudioApplication.requestRecordPermission() else { problem = "Allow the microphone for this app in Settings to talk to Bob."; return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let req = SFSpeechAudioBufferRecognitionRequest()
            req.shouldReportPartialResults = true
            req.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
            request = req
            let input = engine.inputNode
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { [weak self] buffer, _ in
                req.append(buffer)
                let loud = Self.loudness(buffer)
                Task { @MainActor in self?.level = loud }
            }
            engine.prepare()
            try engine.start()
            isListening = true
            task = recognizer.recognitionTask(with: req) { [weak self] result, error in
                Task { @MainActor in
                    guard let self else { return }
                    if let result { self.transcript = result.bestTranscription.formattedString }
                    if error != nil || result?.isFinal == true { self.stop() }
                }
            }
        } catch {
            stop()
            problem = "Could not start listening."
        }
    }

    /// The buffer's loudness on a 0 to 1 scale (about -50 dB to 0 dB), so speech fills the bars and silence leaves them low.
    nonisolated private static func loudness(_ buffer: AVAudioPCMBuffer) -> Double {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        let n = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<n { sum += samples[i] * samples[i] }
        let rms = (sum / Float(n)).squareRoot()
        let db = 20 * log10(max(Double(rms), 0.000_01))
        return min(max((db + 50) / 50, 0), 1)
    }

    func stop() {
        guard isListening || engine.isRunning else { isListening = false; return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
        isListening = false
        level = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
#endif
