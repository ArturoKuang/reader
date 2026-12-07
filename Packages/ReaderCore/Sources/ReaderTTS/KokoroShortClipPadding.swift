import Foundation
import ReaderModels
import ReaderFormats

/// Pads very short clips with trailing silent acoustic frames so Kokoro's fast Core ML
/// vocoder (`SourceGenerator`, minimum 20 acoustic frames / dim-2 size 40) succeeds at
/// the user's exact native speed without falling back to time-stretching, then trims the
/// synthetic trailing silence back off the synthesized waveform.
public enum KokoroShortClipPadding {
    /// 550 ms = 22 acoustic frames (25 ms/frame), clearing the 20-frame minimum even for a
    /// single-phoneme word at 2.0x speed.
    public static let defaultPauseMilliseconds = 550

    /// Punctuation marks present in Kokoro v1.0 `vocab.json` that can carry a trailing pause
    /// without adding any new tokens when already unique at the end of the phoneme string.
    public static let reusableTrailingPunctuation: Set<Character> = [
        ".", "!", "?", "…", "—", ";", ":", ",",
    ]

    /// Candidate sentinel marks (in preference order) appended as `" <sentinel>"` when no
    /// unique trailing punctuation mark can be reused directly.
    public static let sentinelCandidates: [Character] = [
        "…", "—", ";", ":", ",", ".",
    ]

    public struct Plan: Equatable, Sendable {
        public let phonemes: String
        public let pauseCharacter: Character
        public let pauseMilliseconds: Int
        public let appendedSentinel: Bool

        public init(
            phonemes: String,
            pauseCharacter: Character,
            pauseMilliseconds: Int,
            appendedSentinel: Bool
        ) {
            self.phonemes = phonemes
            self.pauseCharacter = pauseCharacter
            self.pauseMilliseconds = pauseMilliseconds
            self.appendedSentinel = appendedSentinel
        }
    }

    /// Builds a silent-pause padding plan for an already-phonemized short utterance.
    ///
    /// When `phonemes` ends with a punctuation mark that occurs only once in the string,
    /// that mark carries the pause directly with zero extra tokens and zero prosody shift.
    /// Otherwise an unused vocab punctuation sentinel is appended at the end.
    public static func plan(
        forPhonemes phonemes: String,
        pauseMilliseconds: Int = defaultPauseMilliseconds
    ) -> Plan? {
        let trimmed = phonemes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let clampedPause = max(pauseMilliseconds, 1)

        if let last = trimmed.last,
           reusableTrailingPunctuation.contains(last),
           trimmed.filter({ $0 == last }).count == 1 {
            return Plan(
                phonemes: trimmed,
                pauseCharacter: last,
                pauseMilliseconds: clampedPause,
                appendedSentinel: false
            )
        }

        let sentinel = sentinelCandidates.first { !trimmed.contains($0) } ?? "…"
        return Plan(
            phonemes: trimmed + " " + String(sentinel),
            pauseCharacter: sentinel,
            pauseMilliseconds: clampedPause,
            appendedSentinel: true
        )
    }

    /// Trims synthetic trailing pause silence down to `tailFramesAfterSpeech` acoustic frames
    /// after the last spoken phoneme and applies a short raised-cosine fade-out so playback
    /// ends cleanly without clicks or dead air.
    public static func trimTrailingPause(
        samples: [Float],
        sampleRate: Int,
        inputIds: [Int32],
        predictedDurations: [Int32],
        tailFramesAfterSpeech: Int = 3,
        fadeOutMilliseconds: Double = 10.0,
        spaceTokenID: Int32 = KokoroWordAligner.defaultSpaceTokenID,
        bosEosTokenID: Int32 = KokoroWordAligner.defaultBosEosTokenID,
        punctuationTokenIDs: Set<Int32> = KokoroWordAligner.defaultPunctuationTokenIDs
    ) -> [Float] {
        guard sampleRate > 0,
              !samples.isEmpty,
              !inputIds.isEmpty,
              inputIds.count == predictedDurations.count else { return samples }

        var cursor = 0
        var lastSpeechEndFrame = 0
        for idx in inputIds.indices {
            let frames = max(Int(predictedDurations[idx]), 0)
            let id = inputIds[idx]
            cursor += frames
            if id != bosEosTokenID && id != spaceTokenID && !punctuationTokenIDs.contains(id) {
                lastSpeechEndFrame = cursor
            }
        }
        let totalFrames = cursor
        guard totalFrames > 0, lastSpeechEndFrame > 0 else { return samples }

        let keepFrames = min(totalFrames, lastSpeechEndFrame + max(tailFramesAfterSpeech, 0))
        guard keepFrames < totalFrames else { return samples }

        let keepSamples = min(
            samples.count,
            Int((Double(samples.count) * Double(keepFrames) / Double(totalFrames)).rounded())
        )
        guard keepSamples > 0, keepSamples < samples.count else { return samples }

        var trimmed = Array(samples.prefix(keepSamples))
        let fadeSamples = min(
            trimmed.count,
            max(0, Int((Double(sampleRate) * fadeOutMilliseconds / 1000.0).rounded()))
        )
        if fadeSamples > 0 {
            let fadeStart = trimmed.count - fadeSamples
            for offset in 0..<fadeSamples {
                let phase = Double(offset + 1) / Double(fadeSamples)
                let gain = Float(0.5 * (1.0 + cos(Double.pi * phase)))
                trimmed[fadeStart + offset] *= gain
            }
        }
        return trimmed
    }

    /// Clamps pre-trim word timings to the trimmed clip duration while keeping spans monotonic.
    public static func clampedTimings(
        _ timings: [KokoroWordTiming],
        toDuration maxDuration: TimeInterval
    ) -> [KokoroWordTiming] {
        let ceiling = max(maxDuration, 0)
        return timings.map { timing in
            let start = min(max(timing.startTime, 0), ceiling)
            let end = min(max(timing.endTime, start), ceiling)
            return KokoroWordTiming(utf16Range: timing.utf16Range, startTime: start, endTime: end)
        }
    }
}
