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
    private struct ChapterStats: Equatable, Sendable {
        var count: Int
        var firstStartSec: Double
        var lastEndSec: Double
        var minSegment: Int
        var maxSegment: Int
    }

    /// Sorted by `startSec` (and monotonically by document position within aligned regions).
    public let words: [AudiobookAlignedWord]
    /// Fraction of document words that received an alignment (`0...1`).
    public let documentCoverage: Double
    /// Average acoustic/alignment confidence across matched words (`0...1`).
    public let averageConfidence: Double
    /// Stored document word count so incremental merges preserve coverage denominator.
    private let storedDocumentWordCount: Int
    /// Sorted copy by document position for `O(log N)` text-to-audio seeking.
    private let wordsByDoc: [AudiobookAlignedWord]
    /// Precomputed per-chapter timing & segment bounds for `O(1)` 30 Hz clock polling.
    private let chapterStats: [Int: ChapterStats]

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
        let byDoc = sortedByTime.sorted { $0.docOrder < $1.docOrder }
        self.wordsByDoc = byDoc
        self.storedDocumentWordCount = documentWordCount
        self.documentCoverage = documentWordCount > 0
            ? min(1.0, Double(sortedByTime.count) / Double(documentWordCount))
            : (sortedByTime.isEmpty ? 0 : 1)
        if sortedByTime.isEmpty {
            self.averageConfidence = 0
        } else {
            let sum = sortedByTime.reduce(0.0) { $0 + Double($1.confidence) }
            self.averageConfidence = sum / Double(sortedByTime.count)
        }
        var stats: [Int: ChapterStats] = [:]
        for w in byDoc {
            if var s = stats[w.chapterIndex] {
                s.count += 1
                s.firstStartSec = min(s.firstStartSec, w.startSec)
                s.lastEndSec = max(s.lastEndSec, w.endSec)
                s.minSegment = min(s.minSegment, w.segmentIndex)
                s.maxSegment = max(s.maxSegment, w.segmentIndex)
                stats[w.chapterIndex] = s
            } else {
                stats[w.chapterIndex] = ChapterStats(
                    count: 1,
                    firstStartSec: w.startSec,
                    lastEndSec: w.endSec,
                    minSegment: w.segmentIndex,
                    maxSegment: w.segmentIndex
                )
            }
        }
        self.chapterStats = stats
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
        let effectiveHold = max(0, maxHoldGap)
        let candidate = words[low]
        if time <= candidate.endSec + effectiveHold {
            return candidate
        }
        // Check duplicate-startSec predecessor with a longer endSec.
        var scan = low - 1
        while scan >= 0 && words[scan].startSec == candidate.startSec {
            if time <= words[scan].endSec + effectiveHold { return words[scan] }
            scan -= 1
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

        // 1. Previous word strictly containing the clicked offset (checked BEFORE next word!).
        if low > 0 {
            let prev = wordsByDoc[low - 1]
            if prev.chapterIndex == chapterIndex,
               prev.segmentIndex == segmentIndex,
               utf16Offset < prev.wordRange.end {
                return (prev.startSec, true)
            }
        }
        // 2. Exact or immediately following word in the same chapter/segment.
        if low < wordsByDoc.count {
            let next = wordsByDoc[low]
            if next.chapterIndex == chapterIndex,
               next.segmentIndex == segmentIndex,
               next.wordRange.location <= utf16Offset + 4 {
                return (next.startSec, true)
            }
        }

        // 3. Interpolate if bracketed within the same chapter (supporting both intra-segment and cross-segment).
        if low > 0, low < wordsByDoc.count {
            let prev = wordsByDoc[low - 1]
            let next = wordsByDoc[low]
            if prev.chapterIndex == chapterIndex, next.chapterIndex == chapterIndex {
                if prev.segmentIndex == next.segmentIndex {
                    let charSpan = max(1, next.wordRange.location - prev.wordRange.end)
                    let charDelta = max(0, utf16Offset - prev.wordRange.end)
                    let fraction = min(max(Double(charDelta) / Double(charSpan), 0), 1)
                    let interpolated = prev.endSec + fraction * max(0, next.startSec - prev.endSec)
                    return (interpolated, charSpan <= 16)
                }
                let segSpan = max(1, next.segmentIndex - prev.segmentIndex)
                let segDelta = max(0, segmentIndex - prev.segmentIndex)
                let fraction = min(max(Double(segDelta) / Double(segSpan), 0), 1)
                let interpolated = prev.endSec + fraction * max(0, next.startSec - prev.endSec)
                return (interpolated, segSpan <= 2)
            }
        }

        // 4. Bounded nearest neighbor in the same chapter (never snap across distant unaligned regions).
        let maxNeighborSegments = 25
        if low < wordsByDoc.count, wordsByDoc[low].chapterIndex == chapterIndex {
            let next = wordsByDoc[low]
            let delta = abs(next.segmentIndex - segmentIndex)
            if delta <= maxNeighborSegments {
                return (next.startSec, delta <= 1)
            }
        }
        if low > 0, wordsByDoc[low - 1].chapterIndex == chapterIndex {
            let prev = wordsByDoc[low - 1]
            let delta = abs(prev.segmentIndex - segmentIndex)
            if delta <= maxNeighborSegments {
                return (prev.startSec, delta <= 1)
            }
        }
        return nil
    }

    /// Merges newly aligned words from a rolling audio window, replacing only the effective covered
    /// span of `windowAlignedWords` and deduplicating by document position so seam words stay intact.
    public func merging(
        windowAlignedWords: [AudiobookAlignedWord],
        windowStartSec: Double,
        windowEndSec: Double,
        documentWordCount: Int = 0
    ) -> AudiobookAlignmentIndex {
        guard !windowAlignedWords.isEmpty else { return self }
        let sortedNew = windowAlignedWords.sorted { lhs, rhs in
            if lhs.startSec != rhs.startSec { return lhs.startSec < rhs.startSec }
            return lhs.docOrder < rhs.docOrder
        }
        let effStart = max(min(windowStartSec, windowEndSec), sortedNew.first!.startSec)
        let effEnd = min(max(windowStartSec, windowEndSec), sortedNew.last!.endSec)
        var newDocKeys: Set<DocKey> = []
        newDocKeys.reserveCapacity(sortedNew.count)
        for w in sortedNew {
            newDocKeys.insert(DocKey(chapter: w.chapterIndex, segment: w.segmentIndex, loc: w.wordRange.location))
        }
        let kept = words.filter { w in
            if newDocKeys.contains(DocKey(chapter: w.chapterIndex, segment: w.segmentIndex, loc: w.wordRange.location)) {
                return false
            }
            if w.startSec == w.endSec {
                return w.startSec < effStart || w.startSec > effEnd
            }
            return w.endSec <= effStart || w.startSec >= effEnd
        }
        let resolvedDocWords = documentWordCount > 0 ? documentWordCount : storedDocumentWordCount
        return AudiobookAlignmentIndex(words: kept + sortedNew, documentWordCount: resolvedDocWords)
    }

    private struct DocKey: Hashable {
        let chapter: Int
        let segment: Int
        let loc: Int
    }

    /// `O(1)` audio time range `(start, end)` for a document chapter.
    /// Overrides `.m4b` chapter markers only when aligned words cover both >=50% of chapter words
    /// AND span from near the beginning to near the end of the chapter (e.g. full `.sync.json`).
    public func chapterTimeRange(
        forChapter chapterIndex: Int,
        in chapters: [TTSChapterPlan],
        audioChapters: [AudiobookChapterMarker],
        totalDuration: TimeInterval
    ) -> (start: Double, end: Double) {
        let safeDur = max(0, totalDuration)
        guard chapters.indices.contains(chapterIndex) else {
            if let stats = chapterStats[chapterIndex], stats.lastEndSec > stats.firstStartSec {
                return (stats.firstStartSec, stats.lastEndSec)
            }
            if let marker = AudiobookTextAligner.matchAudioChapter(
                forDocumentChapter: chapterIndex, in: chapters, audioChapters: audioChapters
            ) {
                return (marker.startSec, marker.endSec)
            }
            return (0, safeDur)
        }
        let chapter = chapters[chapterIndex]
        let expectedWords = chapter.totalWordCount
        if let stats = chapterStats[chapterIndex], stats.lastEndSec > stats.firstStartSec {
            let segCount = chapter.segments.count
            let edgeMargin = max(2, segCount / 10)
            let spansStartAndEnd = segCount <= 2
                || (stats.minSegment <= edgeMargin && stats.maxSegment >= segCount - 1 - edgeMargin)
            let hasFullChapterAlignment = expectedWords > 0
                && Double(stats.count) / Double(expectedWords) >= 0.50
                && spansStartAndEnd
            if hasFullChapterAlignment {
                return (stats.firstStartSec, stats.lastEndSec)
            }
        }
        if let marker = AudiobookTextAligner.matchAudioChapter(
            forDocumentChapter: chapterIndex, in: chapters, audioChapters: audioChapters
        ) {
            return (marker.startSec, marker.endSec)
        }
        if expectedWords == 0,
           let stats = chapterStats[chapterIndex], stats.lastEndSec > stats.firstStartSec {
            return (stats.firstStartSec, stats.lastEndSec)
        }
        guard safeDur > 0, !chapters.isEmpty else { return (0, safeDur) }
        let totalWords = max(1, chapters.reduce(0) { $0 + max($1.totalWordCount, 1) })
        let priorWords = chapters.prefix(chapterIndex).reduce(0) { $0 + max($1.totalWordCount, 1) }
        let thisWords = max(chapter.totalWordCount, 1)
        let start = min((Double(priorWords) / Double(totalWords)) * safeDur, safeDur)
        let end = min((Double(priorWords + thisWords) / Double(totalWords)) * safeDur, safeDur)
        return (start, max(start, end))
    }

    /// Estimates the exact audio timestamp for `(chapterIndex, segmentIndex, utf16Offset)` by projecting
    /// from an already-aligned rolling window using its measured local speaking rate (words/sec).
    /// Returns `nil` if the window has no usable anchor or is too far away to project reliably.
    public static func projectAudioTime(
        forChapter chapterIndex: Int,
        segment segmentIndex: Int,
        utf16Offset: Int,
        in chapters: [TTSChapterPlan],
        fromWindow windowWords: [AudiobookAlignedWord],
        totalDuration: TimeInterval
    ) -> TimeInterval? {
        guard !windowWords.isEmpty, chapters.indices.contains(chapterIndex) else { return nil }
        let sorted = windowWords.sorted { lhs, rhs in
            if lhs.startSec != rhs.startSec { return lhs.startSec < rhs.startSec }
            return lhs.docOrder < rhs.docOrder
        }
        guard let first = sorted.first, let last = sorted.last else { return nil }
        guard abs(first.chapterIndex - chapterIndex) <= 2 || abs(last.chapterIndex - chapterIndex) <= 2 else {
            return nil
        }

        func documentWordOrdinal(chapter: Int, segment: Int, offset: Int) -> Int {
            var count = 0
            for ch in chapters {
                if ch.chapterIndex < chapter {
                    count += ch.totalWordCount
                    continue
                }
                guard ch.chapterIndex == chapter else { break }
                for seg in ch.segments {
                    if seg.segmentIndex < segment {
                        count += seg.wordRanges.count
                        continue
                    }
                    guard seg.segmentIndex == segment else { break }
                    count += seg.wordRanges.prefix(while: { $0.end <= offset }).count
                    break
                }
                break
            }
            return count
        }

        let targetOrd = documentWordOrdinal(chapter: chapterIndex, segment: segmentIndex, offset: utf16Offset)
        let firstOrd = documentWordOrdinal(chapter: first.chapterIndex, segment: first.segmentIndex, offset: first.wordRange.location)
        let lastOrd = documentWordOrdinal(chapter: last.chapterIndex, segment: last.segmentIndex, offset: last.wordRange.location)
        guard lastOrd >= firstOrd else { return nil }

        let spanSec = last.endSec - first.startSec
        let spanWords = max(1, lastOrd - firstOrd + 1)
        let rawRate = (spanSec >= 3.0 && spanWords >= 6) ? (Double(spanWords) / spanSec) : 2.6
        let wordsPerSec = min(max(rawRate, 1.5), 4.5)

        let projected: TimeInterval
        if targetOrd < firstOrd {
            projected = first.startSec - Double(firstOrd - targetOrd) / wordsPerSec
        } else if targetOrd > lastOrd {
            projected = last.endSec + Double(targetOrd - lastOrd) / wordsPerSec
        } else {
            let denom = max(1, lastOrd - firstOrd)
            let frac = Double(targetOrd - firstOrd) / Double(denom)
            projected = first.startSec + frac * max(0, last.startSec - first.startSec)
        }
        return totalDuration > 0 ? min(max(projected, 0), totalDuration) : max(0, projected)
    }
}
