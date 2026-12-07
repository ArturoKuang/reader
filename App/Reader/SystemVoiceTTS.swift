#if DEBUG
import AVFoundation
import Foundation

/// Lightweight `AVSpeechSynthesizer` adapter used in test mode when `READER_TEST_KOKORO_MODELS`
/// is not set (`TTSPolicy.systemOnly`). Runs strictly on-device with macOS system voices and
/// never triggers a Kokoro model download or network connection.
@MainActor
final class SystemVoiceTTS: NSObject, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var token: UInt64 = 0
    private var activeToken: UInt64?
    private var onStart: (() -> Void)?
    private var onWordRange: ((NSRange) -> Void)?
    private var onFinish: (() -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(
        text: String,
        rateMultiplier: Double,
        volume: Float,
        onStart: @escaping () -> Void,
        onWordRange: @escaping (NSRange) -> Void,
        onFinish: @escaping () -> Void
    ) {
        stop()
        token &+= 1
        let current = token
        activeToken = current
        self.onStart = onStart
        self.onWordRange = onWordRange
        self.onFinish = onFinish

        let utterance = AVSpeechUtterance(string: text)
        utterance.volume = volume
        let baseRate = Double(AVSpeechUtteranceDefaultSpeechRate)
        let scaled = baseRate * max(0.5, min(rateMultiplier, 2.5))
        utterance.rate = Float(max(Double(AVSpeechUtteranceMinimumSpeechRate), min(scaled, Double(AVSpeechUtteranceMaximumSpeechRate))))
        synthesizer.speak(utterance)
    }

    func pause() {
        if synthesizer.isSpeaking {
            synthesizer.pauseSpeaking(at: .immediate)
        }
    }

    func resume() -> Bool {
        if synthesizer.isPaused {
            return synthesizer.continueSpeaking()
        }
        return false
    }

    func stop() {
        token &+= 1
        activeToken = nil
        onStart = nil
        onWordRange = nil
        onFinish = nil
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeToken == self.token else { return }
            self.onStart?()
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        willSpeakRangeOfSpeechString characterRange: NSRange,
        utterance: AVSpeechUtterance
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeToken == self.token else { return }
            self.onWordRange?(characterRange)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeToken == self.token else { return }
            self.activeToken = nil
            let finish = self.onFinish
            self.onStart = nil
            self.onWordRange = nil
            self.onFinish = nil
            finish?()
        }
    }
}
#endif
