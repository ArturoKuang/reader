import Foundation
import ReaderModels
import ReaderFormats

// MARK: - Live Document Alignment & Index

/// One document word bound to its exact audio interval.
public struct AudiobookAlignedWord: Equatable, Hashable, Sendable {
    public let chapterIndex: Int
    public let segmentIndex: Int
    public let wordRange: TTSUTF16Range
    public let startSec: Double
    public let endSec: Double
    public let confidence: Float

    public init(
        chapterIndex: Int,
        segmentIndex: Int,
        wordRange: TTSUTF16Range,
        startSec: Double,
        endSec: Double,
        confidence: Float = 1.0
    ) {
        self.chapterIndex = chapterIndex
        self.segmentIndex = segmentIndex
        self.wordRange = wordRange
        self.startSec = startSec
        self.endSec = max(startSec, endSec)
        self.confidence = confidence
    }

    /// Lexicographic document position key.
    internal var docOrder: (Int, Int, Int) {
        (chapterIndex, segmentIndex, wordRange.location)
    }
}

/// Fast bidirectional lookup between live `TTSChapterPlan` coordinates and audiobook timestamps.
public struct AudiobookAlignmentIndex: Equatable, Sendable {
    /// Sorted by `startSec` (and monotonically by document position within aligned regions).
    public let words: [AudiobookAlignedWord]
    /// Fraction of document words that received an alignment (`0...1`).
    public let documentCoverage: Double
    /// Average acoustic/alignment confidence across matched words (`0...1`).
    public let averageConfidence: Double
    /// Sorted copy by document position for `O(log N)` text-to-audio seeking.
    private let wordsByDoc: [AudiobookAlignedWord]

    public var isEmpty: Bool { words.isEmpty }

    public init(
        words: [AudiobookAlignedWord],
        documentWordCount: Int = 0
    ) {
        let sortedByTime = words.sorted { lhs, rhs in
            if lhs.startSec != rhs.startSec { return lhs.startSec < rhs.startSec }
            return lhs.docOrder < rhs.docOrder
        }
        self.words = sortedByTime
        self.wordsByDoc = sortedByTime.sorted { $0.docOrder < $1.docOrder }
        self.documentCoverage = documentWordCount > 0
            ? min(1.0, Double(sortedByTime.count) / Double(documentWordCount))
            : (sortedByTime.isEmpty ? 0 : 1)
        if sortedByTime.isEmpty {
            self.averageConfidence = 0
        } else {
            let sum = sortedByTime.reduce(0.0) { $0 + Double($1.confidence) }
            self.averageConfidence = sum / Double(sortedByTime.count)
        }
    }

    /// Returns the word being spoken at `audioTime` using `O(log N)` binary search.
    /// Keeps the most recent word active across short inter-word pauses (up to `maxHoldGap`).
    public func word(atAudioTime time: TimeInterval, maxHoldGap: TimeInterval = 2.0) -> AudiobookAlignedWord? {
        guard !words.isEmpty, time.isFinite else { return nil }
        if time < words[0].startSec {
            return (words[0].startSec - time) <= 0.35 ? words[0] : nil
        }
        var low = 0
        var high = words.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if words[mid].startSec <= time {
                low = mid
            } else {
                high = mid - 1
            }
        }
        let candidate = words[low]
        if time <= candidate.endSec + maxHoldGap {
            return candidate
        }
        return nil
    }

    /// Maps a document position to an audiobook timestamp using `O(log N)` binary search.
    /// Returns `isExact == true` when an aligned word hits or closely brackets the target.
    public func audioTime(
        forChapter chapterIndex: Int,
        segment segmentIndex: Int,
        utf16Offset: Int
    ) -> (timeSec: TimeInterval, isExact: Bool)? {
        guard !wordsByDoc.isEmpty else { return nil }
        let target = (chapterIndex, segmentIndex, utf16Offset)

        var low = 0
        var high = wordsByDoc.count
        while low < high {
            let mid = (low + high) / 2
            if wordsByDoc[mid].docOrder < target {
                low = mid + 1
            } else {
                high = mid
            }
        }

        // Exact or immediately following word in the same chapter/segment.
        if low < wordsByDoc.count {
            let next = wordsByDoc[low]
            if next.chapterIndex == chapterIndex,
               next.segmentIndex == segmentIndex,
               next.wordRange.location <= utf16Offset + 4 {
                return (next.startSec, true)
            }
        }
        // Previous word containing the clicked offset.
        if low > 0 {
            let prev = wordsByDoc[low - 1]
            if prev.chapterIndex == chapterIndex,
               prev.segmentIndex == segmentIndex,
               utf16Offset < prev.wordRange.end {
                return (prev.startSec, true)
            }
        }

        // Interpolate if bracketed within the same chapter.
        if low > 0, low < wordsByDoc.count {
            let prev = wordsByDoc[low - 1]
            let next = wordsByDoc[low]
            if prev.chapterIndex == chapterIndex, next.chapterIndex == chapterIndex {
                let segSpan = max(1, next.segmentIndex - prev.segmentIndex)
                let segDelta = max(0, segmentIndex - prev.segmentIndex)
                let fraction = min(max(Double(segDelta) / Double(segSpan), 0), 1)
                let interpolated = prev.endSec + fraction * max(0, next.startSec - prev.endSec)
                return (interpolated, segSpan <= 2)
            }
        }

        // Nearest neighbor in the same chapter.
        if low < wordsByDoc.count, wordsByDoc[low].chapterIndex == chapterIndex {
            let next = wordsByDoc[low]
            return (next.startSec, abs(next.segmentIndex - segmentIndex) <= 1)
        }
        if low > 0, wordsByDoc[low - 1].chapterIndex == chapterIndex {
            let prev = wordsByDoc[low - 1]
            return (prev.startSec, abs(prev.segmentIndex - segmentIndex) <= 1)
        }
        return nil
    }

    /// Merges newly aligned words from a rolling audio window `[windowStartSec, windowEndSec]`.
    public func merging(
        windowAlignedWords: [AudiobookAlignedWord],
        windowStartSec: Double,
        windowEndSec: Double,
        documentWordCount: Int = 0
    ) -> AudiobookAlignmentIndex {
        let kept = words.filter { $0.endSec <= windowStartSec || $0.startSec >= windowEndSec }
        return AudiobookAlignmentIndex(words: kept + windowAlignedWords, documentWordCount: documentWordCount)
    }

    /// Audio time range `(start, end)` for a document chapter, falling back to audio chapter markers
    /// or proportional book timing when the chapter is not yet aligned.
    public func chapterTimeRange(
        forChapter chapterIndex: Int,
        in chapters: [TTSChapterPlan],
        audioChapters: [AudiobookChapterMarker],
        totalDuration: TimeInterval
    ) -> (start: Double, end: Double) {
        let chapterWords = wordsByDoc.filter { $0.chapterIndex == chapterIndex }
        if let first = chapterWords.first, let last = chapterWords.last, last.endSec > first.startSec {
            return (first.startSec, last.endSec)
        }
        if let marker = AudiobookTextAligner.matchAudioChapter(
            forDocumentChapter: chapterIndex, in: chapters, audioChapters: audioChapters
        ) {
            return (marker.startSec, marker.endSec)
        }
        guard totalDuration > 0, !chapters.isEmpty else { return (0, max(totalDuration, 0)) }
        let totalWords = max(1, chapters.reduce(0) { $0 + max($1.totalWordCount, 1) })
        let priorWords = chapters.prefix(chapterIndex).reduce(0) { $0 + max($1.totalWordCount, 1) }
        let thisWords = chapters.indices.contains(chapterIndex) ? max(chapters[chapterIndex].totalWordCount, 1) : 1
        let start = (Double(priorWords) / Double(totalWords)) * totalDuration
        let end = (Double(priorWords + thisWords) / Double(totalWords)) * totalDuration
        return (start, max(start, end))
    }
}
