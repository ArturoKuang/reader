import Foundation
import ReaderModels
import ReaderFormats

/// How much text one synthesis page may take. Lengths are UTF-16 units of page text.
public struct TTSPageBudget: Equatable, Sendable {
    /// No further segment is added once the page is this long.
    public var targetUTF16Length: Int
    /// A joined segment never makes the page longer than this.
    public var maxUTF16Length: Int
    /// Cap on the estimated 1.0x seconds; infinite for steady pages.
    public var maxBaseSeconds: TimeInterval
    /// A joinable segment estimated shorter than this is absorbed even past the target,
    /// if it fits the maximums. 1.0 base second is 20 frames at 2.0x, the fewest the
    /// fast vocoder accepts.
    public var absorbShortTailBaseSeconds: TimeInterval = 1.0

    /// Pages that follow another page. Independent of the playback rate, so a
    /// prefetched page is the one planned again at play time.
    public static let steady = TTSPageBudget(targetUTF16Length: 200, maxUTF16Length: 350, maxBaseSeconds: .infinity)

    /// The first page after a start or seek, kept short for a quick first sound.
    public static func opening(maxBaseSeconds: TimeInterval) -> TTSPageBudget {
        TTSPageBudget(targetUTF16Length: 60, maxUTF16Length: 120, maxBaseSeconds: maxBaseSeconds)
    }
}

/// Consecutive segments of one chapter synthesized as a single clip. `text` is its own
/// coordinate space, unrelated to `TTSChapterPlan.fullText`.
public struct TTSSynthesisPage: Equatable, Hashable, Sendable {
    public struct ID: Hashable, Sendable {
        public let chapterIndex: Int
        public let firstSegmentIndex: Int
        /// UTF-16 offset into the first segment.
        public let startOffset: Int
        /// Exclusive.
        public let endSegmentIndex: Int
    }

    public struct Span: Equatable, Hashable, Sendable {
        public let segmentIndex: Int
        /// Where the span begins in its segment; nonzero only for the first span.
        public let segmentStartOffset: Int
        /// Range inside the page's `text`.
        public let pageRange: TTSUTF16Range
    }

    /// One UTF-16 unit between spans.
    public static let separator = " "

    public let id: ID
    public let text: String
    /// Non-empty, with contiguous ascending segment indices.
    public let spans: [Span]
    /// UTF-16 offsets within `text` of hyphens that preceded a PDF line break.
    public let lineBreakHyphenOffsets: [Int]

    public var chapterIndex: Int { id.chapterIndex }
    public var lastSegmentIndex: Int { id.endSegmentIndex - 1 }

    /// The segment and segment-relative offset for a UTF-16 offset into `text`.
    /// Nil for separators and for offsets outside the text.
    public func segmentPosition(atPageOffset offset: Int) -> (segmentIndex: Int, offsetInSegment: Int)? {
        guard let span = spans.first(where: { offset >= $0.pageRange.location && offset < $0.pageRange.end }) else { return nil }
        return (span.segmentIndex, span.segmentStartOffset + offset - span.pageRange.location)
    }

    /// Maps aligner output (page coordinates) into segment coordinates. The result is
    /// parallel to `pageTimings`; a range is clipped to the span where it starts.
    public func segmentTimings(_ pageTimings: [KokoroWordTiming]) -> [TTSPageWordTiming] {
        pageTimings.map { timing in
            let range = timing.utf16Range
            let span = spans.last { $0.pageRange.location <= range.location } ?? spans[0]
            let start = min(max(range.location, span.pageRange.location), span.pageRange.end)
            let end = min(max(range.end, start), span.pageRange.end)
            return TTSPageWordTiming(
                segmentIndex: span.segmentIndex,
                utf16RangeInSegment: TTSUTF16Range(
                    location: span.segmentStartOffset + start - span.pageRange.location,
                    length: end - start
                ),
                startTime: timing.startTime,
                endTime: timing.endTime
            )
        }
    }
}

public struct TTSPageWordTiming: Equatable, Sendable {
    public let segmentIndex: Int
    public let utf16RangeInSegment: TTSUTF16Range
    /// Raw buffer seconds.
    public let startTime: TimeInterval
    public let endTime: TimeInterval
}

public enum TTSSynthesisPager {
    /// The page starting at `offset` in a segment. Deterministic: the same inputs
    /// always give the same page. An offset inside a surrogate pair moves back to the
    /// start of that character. Segments in `isolated` are always pages of their own.
    /// Nil when the segment or offset is out of range.
    public static func page(
        in plan: TTSChapterPlan,
        segmentIndex: Int,
        offset: Int,
        budget: TTSPageBudget,
        isolated: Set<Int> = []
    ) -> TTSSynthesisPage? {
        guard plan.segments.indices.contains(segmentIndex) else { return nil }
        let first = plan.segments[segmentIndex]
        guard offset >= 0, offset < first.utf16Length else { return nil }

        let source = first.text as NSString
        let splitsPair = offset > 0
            && UTF16.isTrailSurrogate(source.character(at: offset))
            && UTF16.isLeadSurrogate(source.character(at: offset - 1))
        let startOffset = splitsPair ? offset - 1 : offset

        var text = source.substring(from: startOffset)
        var spans = [TTSSynthesisPage.Span(
            segmentIndex: segmentIndex,
            segmentStartOffset: startOffset,
            pageRange: TTSUTF16Range(location: 0, length: text.utf16.count)
        )]
        var lineBreakHyphens = first.lineBreakHyphenOffsets.compactMap {
            $0 >= startOffset ? ($0 - startOffset) : nil
        }
        var baseSeconds = TTSTimeEstimator.baseDuration(for: text)
        var previous = first

        for next in plan.segments.dropFirst(segmentIndex + 1) {
            let location = text.utf16.count + TTSSynthesisPage.separator.utf16.count
            guard !isolated.contains(previous.segmentIndex),
                  !isolated.contains(next.segmentIndex),
                  canJoin(previous, next),
                  location + next.utf16Length <= budget.maxUTF16Length,
                  baseSeconds + next.estimatedDurationSec <= budget.maxBaseSeconds,
                  text.utf16.count < budget.targetUTF16Length
                    || next.estimatedDurationSec < budget.absorbShortTailBaseSeconds
            else { break }
            text += TTSSynthesisPage.separator + next.text
            spans.append(TTSSynthesisPage.Span(
                segmentIndex: next.segmentIndex,
                segmentStartOffset: 0,
                pageRange: TTSUTF16Range(location: location, length: next.utf16Length)
            ))
            lineBreakHyphens.append(contentsOf: next.lineBreakHyphenOffsets.map { location + $0 })
            baseSeconds += next.estimatedDurationSec
            previous = next
        }

        let id = TTSSynthesisPage.ID(
            chapterIndex: plan.chapterIndex,
            firstSegmentIndex: segmentIndex,
            startOffset: startOffset,
            endSegmentIndex: previous.segmentIndex + 1
        )
        return TTSSynthesisPage(
            id: id,
            text: text,
            spans: spans,
            lineBreakHyphenOffsets: lineBreakHyphens
        )
    }

    private static let clauseEndings: Set<Character> = [",", ";", ":", "—", "–"]

    /// True when `next` may follow `previous` in one page: they are clauses of one
    /// sentence, or `previous` ends in punctuation. Headings, list items and captions
    /// without punctuation therefore end a page, and no punctuation is invented.
    static func canJoin(_ previous: TTSDocumentSegment, _ next: TTSDocumentSegment) -> Bool {
        if previous.sentenceIndex == next.sentenceIndex { return true }
        guard let last = previous.text.last(where: { !TTSTextPlanner.closers.contains($0) }) else { return false }
        return TTSTextPlanner.latinTerminators.contains(last)
            || TTSTextPlanner.wideTerminators.contains(last)
            || clauseEndings.contains(last)
    }
}

/// One clip's playback clock in segment terms.
public struct TTSPageTimeline: Equatable, Sendable {
    public let page: TTSSynthesisPage
    /// Page coordinates.
    public let pageTimings: [KokoroWordTiming]
    /// Segment coordinates, parallel to `pageTimings`.
    public let words: [TTSPageWordTiming]
    public let rawDuration: TimeInterval

    public init(page: TTSSynthesisPage, pageTimings: [KokoroWordTiming], rawDuration: TimeInterval) {
        self.page = page
        self.pageTimings = pageTimings
        words = page.segmentTimings(pageTimings)
        self.rawDuration = rawDuration
    }

    /// Index into `words` of the word at `playbackSec`, without lookahead.
    public func activeWordIndex(at playbackSec: TimeInterval) -> Int? {
        KokoroWordAligner.activeWordIndex(at: playbackSec, in: pageTimings, leadSeconds: 0)
    }

    /// Chapter 1.0x seconds at `playbackSec`, piecewise linear per segment. Each segment
    /// runs from its first word's start (0 for the first span) to the next segment's.
    /// A later segment without aligned words shares the preceding segment's interval.
    public func baseElapsed(at playbackSec: TimeInterval, in plan: TTSChapterPlan) -> TimeInterval {
        // `.max` clamps to the segment's length.
        let endBase = plan.baseTime(segmentIndex: page.lastSegmentIndex, utf16Offset: .max)
        let time = playbackSec.isNaN ? 0 : max(playbackSec, 0)
        guard time < rawDuration else { return endBase }

        var lower = (
            time: 0.0,
            base: plan.baseTime(segmentIndex: page.id.firstSegmentIndex, utf16Offset: page.id.startOffset)
        )
        var upper = (time: rawDuration, base: endBase)
        for span in page.spans.dropFirst() {
            guard let word = words.first(where: { $0.segmentIndex == span.segmentIndex }) else { continue }
            let knot = (
                time: min(max(word.startTime, lower.time), rawDuration),
                base: plan.baseTime(segmentIndex: span.segmentIndex, utf16Offset: 0)
            )
            if knot.time > time {
                upper = knot
                break
            }
            lower = knot
        }
        // `lower.time <= time < upper.time`, so the interval is never empty.
        let fraction = (time - lower.time) / (upper.time - lower.time)
        return lower.base + fraction * (upper.base - lower.base)
    }
}
