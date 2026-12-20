import ReaderModels
import Foundation

/// Reading mode driven by Reader's Read Aloud / Pacer pill.
public enum TTSReadingMode: String, Codable, Equatable, Sendable, CaseIterable {
    /// Spoken neural/system TTS with synchronized sentence and word highlights.
    case audio
    /// Visual-only on-page pacer with adaptive dwell and optional focus spotlight.
    case pacer

    public var label: String {
        switch self {
        case .audio: return "Read Aloud"
        case .pacer: return "Silent Pacer"
        }
    }
}

/// One timed word step inside a paced segment.
public struct PacedWordStep: Equatable, Sendable {
    public let wordRange: TTSUTF16Range
    public let startOffset: TimeInterval
    public let duration: TimeInterval

    public var endOffset: TimeInterval { startOffset + duration }

    public init(wordRange: TTSUTF16Range, startOffset: TimeInterval, duration: TimeInterval) {
        self.wordRange = wordRange
        self.startOffset = startOffset
        self.duration = duration
    }
}

/// Pure timing and gradual speed-ramping calculations shared by Silent Visual Pacer
/// and Read Aloud.
public enum ReadingPacerTiming {
    public static let minWPM = 150
    public static let maxWPM = 700
    public static let defaultWPM = PacerDefaults.defaultWPM
    public static let defaultRampStepWPM = 15
    public static let defaultRampTargetWPM = PacerDefaults.defaultRampTargetWPM
    public static let defaultRampIntervalSeconds: TimeInterval = 120

    public static let wpmPresets: [Int] = [220, 260, 300, 350, 400, 450, 500, 600]
    public static let audioRampStep: Double = 0.05
    public static let audioRampTargetPresets: [Double] = [1.25, 1.5, 1.75, 2.0]
    public static let pacerRampTargetPresets: [Int] = [360, 420, 480, 550]

    public static func clampedWPM(_ wpm: Int) -> Int {
        min(max(wpm, minWPM), maxWPM)
    }

    public static func formatWPM(_ wpm: Int) -> String {
        "\(clampedWPM(wpm)) WPM"
    }

    /// Computes the active Silent Pacer WPM after `elapsedReadingSeconds` of active play.
    /// Only ramps upward toward `targetWPM`; never slows down a base WPM already above target.
    public static func effectiveWPM(
        baseWPM: Int,
        elapsedReadingSeconds: TimeInterval,
        rampEnabled: Bool,
        stepWPM: Int = defaultRampStepWPM,
        intervalSeconds: TimeInterval = defaultRampIntervalSeconds,
        targetWPM: Int = defaultRampTargetWPM
    ) -> Int {
        let base = clampedWPM(baseWPM)
        guard rampEnabled, elapsedReadingSeconds > 0, intervalSeconds > 0, stepWPM > 0 else {
            return base
        }
        let ceiling = max(base, clampedWPM(targetWPM))
        let steps = Int(floor(elapsedReadingSeconds / intervalSeconds))
        guard steps > 0 else { return base }
        return min(ceiling, base + steps * stepWPM)
    }

    /// Computes the active Read Aloud rate multiplier after `elapsedReadingSeconds` of active play.
    public static func effectiveAudioRate(
        baseRate: Double,
        elapsedReadingSeconds: TimeInterval,
        rampEnabled: Bool,
        step: Double = audioRampStep,
        intervalSeconds: TimeInterval = defaultRampIntervalSeconds,
        targetRate: Double = 1.5
    ) -> Double {
        let base = TTSRateMapper.clampedMultiplier(baseRate)
        guard rampEnabled, elapsedReadingSeconds > 0, intervalSeconds > 0, step > 0 else {
            return base
        }
        let ceiling = max(base, TTSRateMapper.clampedMultiplier(targetRate))
        let steps = Int(floor(elapsedReadingSeconds / intervalSeconds))
        guard steps > 0 else { return base }
        let raw = base + Double(steps) * step
        let rounded = (raw * 100).rounded() / 100
        return min(ceiling, TTSRateMapper.clampedMultiplier(rounded))
    }

    /// Adaptive dwell time for a single word at `wpm`.
    /// Longer words, concept terms, and clause/sentence boundaries receive proportional extra dwell
    /// so the reader's eyes never get rushed over dense arguments.
    public static func wordDwellSeconds(
        word: String,
        trailingContext: String,
        isLastWordInSegment: Bool,
        wpm: Int,
        emphasizedTerms: Set<String> = []
    ) -> TimeInterval {
        let speed = Double(clampedWPM(wpm))
        let base = 60.0 / speed
        let letters = word.filter { $0.isLetter || $0.isNumber }
        let charCount = letters.count

        let lengthFactor: Double
        if charCount <= 3 {
            lengthFactor = 0.86
        } else if charCount <= 7 {
            lengthFactor = 1.0
        } else {
            lengthFactor = 1.0 + min(0.45, Double(charCount - 7) * 0.06)
        }

        var dwell = base * lengthFactor
        let normalized = letters.lowercased()
        if !normalized.isEmpty, emphasizedTerms.contains(normalized) {
            dwell *= 1.22
        }

        let boundary = trailingContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if boundary.contains(where: { ".!?…".contains($0) }) {
            dwell += base * 0.95
        } else if boundary.contains(where: { ",;:—–-".contains($0) }) {
            dwell += base * 0.45
        }

        if isLastWordInSegment {
            dwell += base * 0.35
        }

        return max(0.06, dwell)
    }

    /// Builds a cumulative per-word dwell timeline for `segment`.
    public static func wordTimeline(
        for segment: TTSDocumentSegment,
        wpm: Int,
        emphasizedTerms: Set<String> = []
    ) -> [PacedWordStep] {
        let nsText = segment.text as NSString
        let totalLength = nsText.length
        guard !segment.wordRanges.isEmpty else {
            let fallbackRange = TTSUTF16Range(location: 0, length: totalLength)
            let fallbackDuration = max(0.25, 60.0 / Double(clampedWPM(wpm)))
            return [PacedWordStep(wordRange: fallbackRange, startOffset: 0, duration: fallbackDuration)]
        }

        var steps: [PacedWordStep] = []
        steps.reserveCapacity(segment.wordRanges.count)
        var cursor: TimeInterval = 0

        for (index, range) in segment.wordRanges.enumerated() {
            let safeStart = min(max(range.location, 0), totalLength)
            let safeEnd = min(max(range.end, safeStart), totalLength)
            let safeRange = TTSUTF16Range(location: safeStart, length: safeEnd - safeStart)
            let word = nsText.substring(with: safeRange.nsRange)

            let nextStart: Int
            if index + 1 < segment.wordRanges.count {
                nextStart = min(max(segment.wordRanges[index + 1].location, safeEnd), totalLength)
            } else {
                nextStart = totalLength
            }
            let trailing = nextStart > safeEnd
                ? nsText.substring(with: NSRange(location: safeEnd, length: nextStart - safeEnd))
                : ""

            let duration = wordDwellSeconds(
                word: word,
                trailingContext: trailing,
                isLastWordInSegment: index == segment.wordRanges.count - 1,
                wpm: wpm,
                emphasizedTerms: emphasizedTerms
            )
            steps.append(PacedWordStep(wordRange: safeRange, startOffset: cursor, duration: duration))
            cursor += duration
        }
        return steps
    }

    /// Extract single-word terms from concept names and aliases.
    public static func emphasizedTerms(from candidates: [String]) -> Set<String> {
        Set(candidates.flatMap { text in
            text.lowercased().split { !$0.isLetter && !$0.isNumber }
                .filter { $0.count >= 4 }.map(String.init)
        })
    }
}
