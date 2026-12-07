import XCTest
@testable import ReaderCore
@testable import ReaderModels
@testable import ReaderFormats
@testable import ReaderStorage
@testable import ReaderAI
@testable import ReaderTTS
@testable import ReaderUpdater

private func makePlan(
    _ text: String,
    maxUTF16Length: Int = TTSTextPlanner.defaultMaxUTF16Length,
    chapterIndex: Int = 0
) -> TTSChapterPlan {
    var sentences: [Int] = []
    var sentence = 0
    let pieces = TTSTextPlanner.segmentText(text, maxUTF16Length: maxUTF16Length)
    // `segmentText` drops sentence numbers. An unlimited split yields whole
    // sentences, so pieces inside the same one share a number.
    let whole = TTSTextPlanner.segmentText(text, maxUTF16Length: .max)
    for piece in pieces {
        while sentence + 1 < whole.count, piece.range.location >= whole[sentence].range.end { sentence += 1 }
        sentences.append(sentence)
    }
    let segments = zip(pieces, sentences).map { piece, sentence in
        TTSDocumentSegment(
            sentenceIndex: sentence,
            text: piece.text,
            wordRanges: piece.words,
            locator: .web(sectionIndex: 0, textOffset: piece.range.location, textLength: piece.range.length)
        )
    }
    return TTSChapterPlan(chapterIndex: chapterIndex, title: "Test", totalChapters: chapterIndex + 1, segments: segments)
}

private func substring(_ text: String, _ range: TTSUTF16Range) -> String {
    (text as NSString).substring(with: range.nsRange)
}

/// A budget that joins everything joinable.
private let unbounded = TTSPageBudget(targetUTF16Length: 10_000, maxUTF16Length: 10_000, maxBaseSeconds: .infinity)

/// One timing per page word, `secondsPerWord` apart.
private func evenTimings(_ page: TTSSynthesisPage, secondsPerWord: TimeInterval = 0.5) -> [KokoroWordTiming] {
    TTSTextPlanner.wordRanges(in: page.text).enumerated().map { index, range in
        KokoroWordTiming(
            utf16Range: range,
            startTime: Double(index) * secondsPerWord,
            endTime: Double(index + 1) * secondsPerWord
        )
    }
}

final class TTSSynthesisPagingTests: XCTestCase {
    private func page(
        _ plan: TTSChapterPlan,
        _ segmentIndex: Int = 0,
        offset: Int = 0,
        budget: TTSPageBudget = .steady,
        isolated: Set<Int> = [],
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> TTSSynthesisPage {
        try XCTUnwrap(
            TTSSynthesisPager.page(in: plan, segmentIndex: segmentIndex, offset: offset, budget: budget, isolated: isolated),
            file: file, line: line
        )
    }

    private func segmentIndices(_ page: TTSSynthesisPage) -> [Int] {
        page.spans.map(\.segmentIndex)
    }

    // MARK: - Paging

    func testPageJoinsWithSingleSpaceAndExactSpans() throws {
        let plan = makePlan("One fish. Two fish!\nRed fish?")
        let result = try page(plan, budget: unbounded)

        XCTAssertEqual(result.text, "One fish. Two fish! Red fish?")
        XCTAssertEqual(result.spans.map(\.pageRange), [
            TTSUTF16Range(location: 0, length: 9),
            TTSUTF16Range(location: 10, length: 9),
            TTSUTF16Range(location: 20, length: 9),
        ])
        for span in result.spans {
            XCTAssertEqual(substring(result.text, span.pageRange), plan.segments[span.segmentIndex].text)
            XCTAssertEqual(span.segmentStartOffset, 0)
        }
        XCTAssertEqual(result.id, TTSSynthesisPage.ID(chapterIndex: 0, firstSegmentIndex: 0, startOffset: 0, endSegmentIndex: 3))
        XCTAssertEqual(result.lastSegmentIndex, 2)
    }

    func testSteadyPageStopsAtTargetAndNeverExceedsMax() throws {
        let sentence = "The quick brown fox jumps over the lazy dog near the river."
        let plan = makePlan(Array(repeating: sentence, count: 12).joined(separator: " "))
        let result = try page(plan)
        let length = result.text.utf16.count

        XCTAssertEqual(segmentIndices(result), [0, 1, 2, 3])
        XCTAssertGreaterThanOrEqual(length, TTSPageBudget.steady.targetUTF16Length)
        XCTAssertLessThanOrEqual(length, TTSPageBudget.steady.maxUTF16Length)
        // The page was still short of the target before its last segment.
        XCTAssertLessThan(result.spans[2].pageRange.end, TTSPageBudget.steady.targetUTF16Length)

        // Below the target, a segment that would pass the maximum is left out.
        let first = String(repeating: "alpha ", count: 24) + "end."
        let second = String(repeating: "bravo ", count: 40) + "end."
        let uneven = makePlan(first + " " + second)
        XCTAssertEqual(uneven.segments.count, 2)
        XCTAssertEqual(segmentIndices(try page(uneven)), [0])

        XCTAssertLessThanOrEqual(TTSPageBudget.steady.maxUTF16Length, TTSTextPlanner.defaultMaxUTF16Length)
    }

    func testOverlongSegmentIsItsOwnPage() throws {
        let long = String(repeating: "word ", count: 71) + "ends."
        XCTAssertEqual(long.utf16.count, 360)
        let plan = makePlan(long + " Short one.")
        XCTAssertEqual(plan.segments.first?.text, long)

        let result = try page(plan)
        XCTAssertEqual(result.spans.count, 1)
        XCTAssertEqual(result.text, long)
    }

    func testPageNeverCrossesChapterAndOutOfRangeIsNil() throws {
        let chapters = [makePlan("First. Second."), makePlan("Third. Fourth.", chapterIndex: 1)]
        let result = try page(chapters[0], 1, budget: unbounded)
        XCTAssertEqual(result.text, "Second.")
        XCTAssertEqual(result.chapterIndex, 0)
        XCTAssertEqual(try page(chapters[1], budget: unbounded).chapterIndex, 1)

        let length = chapters[0].segments[0].utf16Length
        for (segment, offset) in [(-1, 0), (2, 0), (0, -1), (0, length), (0, length + 5)] {
            XCTAssertNil(
                TTSSynthesisPager.page(in: chapters[0], segmentIndex: segment, offset: offset, budget: .steady),
                "segment \(segment) offset \(offset)"
            )
        }
        XCTAssertNil(TTSSynthesisPager.page(in: makePlan(""), segmentIndex: 0, offset: 0, budget: .steady))
    }

    func testMidSegmentStartSlicesFirstSegmentAndMapsBack() throws {
        let plan = makePlan("Hello there, my friend. Goodbye now.")
        let result = try page(plan, offset: 13, budget: unbounded)
        XCTAssertEqual(result.text, "my friend. Goodbye now.")

        let shifted = try page(plan, offset: 12, budget: unbounded)
        XCTAssertEqual(shifted.text, " my friend. Goodbye now.")
        XCTAssertEqual(shifted.spans[0].segmentStartOffset, 12)
        XCTAssertEqual(shifted.spans[1].segmentStartOffset, 0)
        XCTAssertEqual(shifted.id.startOffset, 12)

        let inFirst = try XCTUnwrap(shifted.segmentPosition(atPageOffset: 4))
        XCTAssertEqual(inFirst.segmentIndex, 0)
        XCTAssertEqual(inFirst.offsetInSegment, 16)
        let inSecond = try XCTUnwrap(shifted.segmentPosition(atPageOffset: shifted.spans[1].pageRange.location + 8))
        XCTAssertEqual(inSecond.segmentIndex, 1)
        XCTAssertEqual(inSecond.offsetInSegment, 8)
    }

    func testSeparatorAndOutsideOffsetsHaveNoSegmentPosition() throws {
        let result = try page(makePlan("One. Two."), budget: unbounded)
        XCTAssertEqual(result.segmentPosition(atPageOffset: 3)?.segmentIndex, 0)
        XCTAssertNil(result.segmentPosition(atPageOffset: 4))
        XCTAssertEqual(result.segmentPosition(atPageOffset: 5)?.segmentIndex, 1)
        XCTAssertEqual(result.segmentPosition(atPageOffset: 5)?.offsetInSegment, 0)
        XCTAssertNil(result.segmentPosition(atPageOffset: -1))
        XCTAssertNil(result.segmentPosition(atPageOffset: result.text.utf16.count))
    }

    func testEveryUTF16StartOffsetGivesWellFormedText() throws {
        let plan = makePlan("A 😀 family 👨‍👩‍👧 and cafe\u{301}. Next.")
        let first = plan.segments[0]
        for offset in 0..<first.utf16Length {
            let result = try page(plan, offset: offset, budget: unbounded)
            XCTAssertFalse(result.text.unicodeScalars.contains("\u{FFFD}"), "offset \(offset)")
            XCTAssertLessThanOrEqual(result.id.startOffset, offset)
            XCTAssertGreaterThanOrEqual(result.id.startOffset, offset - 1)
            XCTAssertEqual(result.spans[0].segmentStartOffset, result.id.startOffset)
            XCTAssertEqual(
                substring(result.text, result.spans[0].pageRange),
                (first.text as NSString).substring(from: result.id.startOffset)
            )
        }
        // Offset 3 is the second half of 😀.
        XCTAssertEqual(try page(plan, offset: 3).id.startOffset, 2)
    }

    func testUnpunctuatedSegmentEndsPageButClausesOfOneSentenceJoin() throws {
        let headed = makePlan("Chapter One\nThe story begins. It goes on.")
        XCTAssertEqual(try page(headed, budget: unbounded).text, "Chapter One")
        XCTAssertEqual(try page(headed, 1, budget: unbounded).text, "The story begins. It goes on.")

        let clauses = makePlan("we walked along the shore until the sun went down behind the hills", maxUTF16Length: 24)
        XCTAssertGreaterThan(clauses.segments.count, 1)
        XCTAssertEqual(Set(clauses.segments.map(\.sentenceIndex)).count, 1)
        XCTAssertEqual(try page(clauses, budget: unbounded).spans.count, clauses.segments.count)

        for ending in [".", "?\"", "…", "。", ".)”", ",", ";", ":", "—", "–"] {
            XCTAssertTrue(TTSSynthesisPager.canJoin(segment("Before\(ending)", 0), segment("After.", 1)), ending)
        }
        for text in ["Heading", "A caption)", "\"”"] {
            XCTAssertFalse(TTSSynthesisPager.canJoin(segment(text, 0), segment("After.", 1)), text)
        }
    }

    private func segment(_ text: String, _ sentence: Int) -> TTSDocumentSegment {
        TTSDocumentSegment(
            sentenceIndex: sentence,
            text: text,
            wordRanges: TTSTextPlanner.wordRanges(in: text),
            locator: .web(sectionIndex: 0, textOffset: 0, textLength: text.utf16.count)
        )
    }

    func testIsolatedSegmentsAreSolo() throws {
        let plan = makePlan("Zero. One. Two. Three. Four.")
        XCTAssertEqual(segmentIndices(try page(plan, 0, budget: unbounded, isolated: [2])), [0, 1])
        XCTAssertEqual(segmentIndices(try page(plan, 2, budget: unbounded, isolated: [2])), [2])
        XCTAssertEqual(segmentIndices(try page(plan, 3, budget: unbounded, isolated: [2])), [3, 4])
    }

    func testShortTailIsAbsorbedPastTarget() throws {
        let long = String(repeating: "alpha ", count: 34) + "end."
        let plan = makePlan(long + " No. This following sentence is long enough to wait for the next page.")
        XCTAssertGreaterThanOrEqual(long.utf16.count, TTSPageBudget.steady.targetUTF16Length)
        XCTAssertLessThan(plan.segments[1].estimatedDurationSec, 1.0)
        XCTAssertGreaterThan(plan.segments[2].estimatedDurationSec, 1.0)
        XCTAssertEqual(segmentIndices(try page(plan)), [0, 1])

        // The maximum still applies to a short tail.
        var tight = TTSPageBudget.steady
        tight.maxUTF16Length = long.utf16.count + 2
        XCTAssertEqual(segmentIndices(try page(plan, budget: tight)), [0])
    }

    func testOpeningBudgetScalesWithSpeed() throws {
        let plan = makePlan(Array(repeating: "We go now.", count: 30).joined(separator: " "))
        let frames = KokoroFrameBudget()
        func opening(_ speed: Float) throws -> TTSSynthesisPage {
            try page(plan, budget: .opening(
                maxBaseSeconds: frames.maxBaseSeconds(forFrames: frames.openingMaxFrames, speed: speed)
            ))
        }
        let normal = try opening(1.0)
        let double = try opening(2.0)

        XCTAssertGreaterThan(double.spans.count, normal.spans.count)
        XCTAssertLessThanOrEqual(double.text.utf16.count, 120)
        XCTAssertLessThanOrEqual(
            normal.spans.reduce(0) { $0 + plan.segments[$1.segmentIndex].estimatedDurationSec },
            4.0
        )
        let budget = TTSPageBudget.opening(maxBaseSeconds: 4)
        XCTAssertEqual(budget.targetUTF16Length, 60)
        XCTAssertEqual(budget.maxUTF16Length, 120)
    }

    func testChainedPagesCoverEverySegmentOnce() throws {
        let fragments = [
            "Yes.", "No!", "A heading without punctuation\n", "It was a bright cold day in April.",
            String(repeating: "and the long sentence keeps going, ", count: 14) + "until it stops.",
            "Wait:", "\"Why?\"", String(repeating: "unbroken ", count: 50) + "run.", "Then 😀 we left.",
        ]
        let text = (0..<120).map { fragments[($0 * 7 + $0 / 5) % fragments.count] }.joined(separator: " ")
        let plan = makePlan(text)
        XCTAssertGreaterThan(plan.segments.count, 80)

        let budgets: [TTSPageBudget] = [.steady, .opening(maxBaseSeconds: 4), .opening(maxBaseSeconds: 8)]
        let isolations: [Set<Int>] = [[], [0], [2, 3, 4], Set(stride(from: 0, to: plan.segments.count, by: 5)), Set(plan.segments.indices)]
        let starts = [(0, 0), (0, 2), (4, 1), (17, 0), (plan.segments.count - 1, 0)]

        for budget in budgets {
            for isolated in isolations {
                for (startSegment, startOffset) in starts {
                    var segmentIndex = startSegment
                    var offset = min(startOffset, plan.segments[startSegment].utf16Length - 1)
                    var covered: [Int] = []
                    while segmentIndex < plan.segments.count {
                        let result = try page(plan, segmentIndex, offset: offset, budget: budget, isolated: isolated)
                        XCTAssertEqual(result, try page(plan, segmentIndex, offset: offset, budget: budget, isolated: isolated))
                        assertInvariants(result, plan: plan, budget: budget, isolated: isolated)
                        covered += segmentIndices(result)
                        segmentIndex = result.lastSegmentIndex + 1
                        offset = 0
                    }
                    XCTAssertEqual(covered, Array(startSegment..<plan.segments.count))
                }
            }
        }
    }

    private func assertInvariants(
        _ page: TTSSynthesisPage,
        plan: TTSChapterPlan,
        budget: TTSPageBudget,
        isolated: Set<Int>
    ) {
        XCTAssertFalse(page.spans.isEmpty)
        XCTAssertEqual(page.spans[0].pageRange.location, 0)
        XCTAssertEqual(page.spans.last?.pageRange.end, page.text.utf16.count)
        for (previous, next) in zip(page.spans, page.spans.dropFirst()) {
            XCTAssertEqual(next.pageRange.location, previous.pageRange.end + 1)
            XCTAssertEqual(next.segmentIndex, previous.segmentIndex + 1)
            XCTAssertEqual(substring(page.text, TTSUTF16Range(location: previous.pageRange.end, length: 1)), " ")
        }
        for span in page.spans {
            let source = plan.segments[span.segmentIndex].text as NSString
            XCTAssertEqual(substring(page.text, span.pageRange), source.substring(from: span.segmentStartOffset))
        }
        XCTAssertEqual(page.id.endSegmentIndex, page.spans[page.spans.count - 1].segmentIndex + 1)
        XCTAssertLessThanOrEqual(page.text.utf16.count, max(budget.maxUTF16Length, page.spans[0].pageRange.length))
        if page.spans.count > 1 {
            XCTAssertTrue(isolated.isDisjoint(with: segmentIndices(page)))
        }
    }

    func testPageWordRangesEqualSegmentWordRanges() throws {
        let plan = makePlan("""
        The U.S. economy grew, e.g. in services. I don’t know why.
        It cost $45 and pi is 3.14 exactly. He stopped—
        “Curly quotes,” she said. ‘Single ones.’ A 😀 smile and a 👨‍👩‍👧 family 𝒳 here.
        The end.
        """)
        XCTAssertGreaterThan(plan.segments.count, 5)

        // Offset 4 starts the first segment at "U.S.".
        for startOffset in [0, 4] {
            var segmentIndex = 0
            var offset = startOffset
            var mapped: [[Int]] = []
            var joined = false
            while segmentIndex < plan.segments.count {
                let result = try page(plan, segmentIndex, offset: offset, budget: unbounded)
                joined = joined || result.spans.count > 1
                for range in TTSTextPlanner.wordRanges(in: result.text) {
                    let position = try XCTUnwrap(result.segmentPosition(atPageOffset: range.location))
                    mapped.append([position.segmentIndex, position.offsetInSegment, range.length])
                }
                segmentIndex = result.lastSegmentIndex + 1
                offset = 0
            }
            let expected = plan.segments.flatMap { segment in
                segment.wordRanges
                    .filter { segment.segmentIndex > 0 || $0.location >= startOffset }
                    .map { [segment.segmentIndex, $0.location, $0.length] }
            }
            XCTAssertTrue(joined)
            XCTAssertEqual(mapped, expected, "start offset \(startOffset)")
        }
    }

    // MARK: - Alignment and timeline

    func testAlignerMultiSentencePageWithNumberExpansion() throws {
        let text = try page(makePlan("It cost $45. Then we left."), budget: unbounded).text
        XCTAssertEqual(text, "It cost $45. Then we left.")

        let bos = KokoroWordAligner.defaultBosEosTokenID
        let space = KokoroWordAligner.defaultSpaceTokenID
        let period: Int32 = 4
        let speech: Int32 = 50
        // "It cost forty five dollars. Then we left."
        let tokens: [(id: Int32, frames: Int32)] = [
            (bos, 2),
            (speech, 6), (space, 2), (speech, 14), (space, 2),
            (speech, 18), (space, 2), (speech, 16), (space, 2), (speech, 22), (period, 8), (space, 30),
            (speech, 10), (space, 2), (speech, 8), (space, 2), (speech, 18), (period, 8),
            (bos, 2),
        ]
        let ids = tokens.map(\.id)
        let durations = tokens.map(\.frames)
        let duration = Double(durations.reduce(0, +)) * 0.025
        let spoken = KokoroWordAligner.spokenWordSpans(inputIds: ids, predictedDurations: durations, rawAudioDuration: duration)
        XCTAssertEqual(spoken.count, 8)

        func align(_ normalized: String?) -> [KokoroWordTiming] {
            KokoroWordAligner.align(
                sliceText: text, sliceUTF16Offset: 0, rawAudioDuration: duration,
                inputIds: ids, predictedDurations: durations, normalizedText: normalized
            )
        }
        let anchored = align("It cost forty five dollars. Then we left.")
        XCTAssertEqual(anchored.map { substring(text, $0.utf16Range) }, ["It", "cost", "45", "Then", "we", "left"])
        XCTAssertEqual(anchored[2].startTime, spoken[2].start, accuracy: 1e-9)
        XCTAssertEqual(anchored[2].endTime, spoken[4].end, accuracy: 1e-9)
        for (display, voiced) in [(3, 5), (4, 6), (5, 7)] {
            XCTAssertEqual(anchored[display].startTime, spoken[voiced].start, accuracy: 1e-9)
            XCTAssertEqual(anchored[display].endTime, spoken[voiced].end, accuracy: 1e-9)
        }

        // Without normalized text the alignment is only proportional, which is why
        // multi-sentence pages never take the padded path that drops it.
        let proportional = align(nil)
        XCTAssertEqual(proportional.count, 6)
        XCTAssertEqual(proportional.map(\.startTime), proportional.map(\.startTime).sorted())
        XCTAssertGreaterThan(abs(proportional[3].startTime - spoken[5].start), 0.1)
    }

    func testSegmentTimingsMapPageCoordinatesToSegments() throws {
        let result = try page(makePlan("Hello big world. Bye now."), offset: 6, budget: unbounded)
        XCTAssertEqual(result.text, "big world. Bye now.")
        let mapped = result.segmentTimings(evenTimings(result))

        XCTAssertEqual(mapped.map(\.segmentIndex), [0, 0, 1, 1])
        XCTAssertEqual(mapped.map(\.utf16RangeInSegment), [
            TTSUTF16Range(location: 6, length: 3),
            TTSUTF16Range(location: 10, length: 5),
            TTSUTF16Range(location: 0, length: 3),
            TTSUTF16Range(location: 4, length: 3),
        ])
        XCTAssertEqual(mapped.map(\.startTime), [0, 0.5, 1.0, 1.5])
        XCTAssertEqual(mapped.map(\.endTime), [0.5, 1.0, 1.5, 2.0])
        XCTAssertEqual(result.segmentTimings([]), [])
    }

    func testSegmentTimingsClampRangesToTheOwningSpan() throws {
        let result = try page(makePlan("One. Two."), budget: unbounded)
        func timing(_ location: Int, _ length: Int) -> KokoroWordTiming {
            KokoroWordTiming(utf16Range: TTSUTF16Range(location: location, length: length), startTime: 0, endTime: 1)
        }
        // Across the boundary, on the separator, and past the end.
        let mapped = result.segmentTimings([timing(0, 9), timing(4, 1), timing(7, 20), timing(40, 3)])
        XCTAssertEqual(mapped.map(\.segmentIndex), [0, 0, 1, 1])
        XCTAssertEqual(mapped.map(\.utf16RangeInSegment), [
            TTSUTF16Range(location: 0, length: 4),
            TTSUTF16Range(location: 4, length: 0),
            TTSUTF16Range(location: 2, length: 2),
            TTSUTF16Range(location: 4, length: 0),
        ])
    }

    func testTimelineActiveWordAcrossSegmentBoundary() throws {
        let result = try page(makePlan("Hello world. Bye now."), budget: unbounded)
        let timeline = TTSPageTimeline(page: result, pageTimings: evenTimings(result), rawDuration: 2.0)

        XCTAssertEqual(timeline.words.count, timeline.pageTimings.count)
        XCTAssertEqual(timeline.activeWordIndex(at: 0), 0)
        // No lookahead: just before the boundary is still the first segment.
        XCTAssertEqual(timeline.activeWordIndex(at: 0.999), 1)
        XCTAssertEqual(timeline.activeWordIndex(at: 1.0), 2)
        XCTAssertEqual(timeline.words[1].segmentIndex, 0)
        XCTAssertEqual(timeline.words[2].segmentIndex, 1)
        XCTAssertEqual(timeline.words[2].utf16RangeInSegment, TTSUTF16Range(location: 0, length: 3))
        XCTAssertEqual(timeline.activeWordIndex(at: 99), 3)
        XCTAssertNil(TTSPageTimeline(page: result, pageTimings: [], rawDuration: 2).activeWordIndex(at: 1))
    }

    func testTimelineBaseElapsedHitsSegmentBoundariesAndIsMonotonic() throws {
        let plan = makePlan("Alpha bravo charlie. Delta echo. Foxtrot golf hotel india. Juliet.")
        for (segmentIndex, offset) in [(0, 0), (1, 6)] {
            let result = try page(plan, segmentIndex, offset: offset, budget: unbounded)
            let timings = evenTimings(result)
            let duration = Double(timings.count) * 0.5 + 0.5
            let timeline = TTSPageTimeline(page: result, pageTimings: timings, rawDuration: duration)

            XCTAssertEqual(timeline.baseElapsed(at: 0, in: plan), plan.baseTime(segmentIndex: segmentIndex, utf16Offset: offset))
            XCTAssertEqual(timeline.baseElapsed(at: -1, in: plan), timeline.baseElapsed(at: 0, in: plan))
            let boundary = try XCTUnwrap(timeline.words.first { $0.segmentIndex == 2 })
            XCTAssertEqual(timeline.baseElapsed(at: boundary.startTime, in: plan), plan.baseTime(segmentIndex: 2, utf16Offset: 0))
            let end = plan.baseTime(segmentIndex: 3, utf16Offset: plan.segments[3].utf16Length)
            XCTAssertEqual(timeline.baseElapsed(at: duration, in: plan), end)
            XCTAssertEqual(timeline.baseElapsed(at: duration + 5, in: plan), end)
            assertStrictlyIncreasing(timeline, plan: plan)
        }
    }

    func testTimelineWithoutWordsIsLinearOverThePage() throws {
        let plan = makePlan("Alpha bravo. Charlie delta.")
        let result = try page(plan, budget: unbounded)
        let timeline = TTSPageTimeline(page: result, pageTimings: [], rawDuration: 4)
        let end = plan.estimatedDurationSec

        XCTAssertEqual(timeline.baseElapsed(at: 0, in: plan), 0)
        XCTAssertEqual(timeline.baseElapsed(at: 1, in: plan), end / 4, accuracy: 1e-9)
        XCTAssertEqual(timeline.baseElapsed(at: 4, in: plan), end)
        XCTAssertEqual(timeline.baseElapsed(at: .nan, in: plan), 0)
        assertStrictlyIncreasing(timeline, plan: plan)

        let empty = TTSPageTimeline(page: result, pageTimings: [], rawDuration: 0)
        XCTAssertEqual(empty.baseElapsed(at: 0, in: plan), end)
    }

    func testTimelineSegmentWithoutWordsSharesThePreviousInterval() throws {
        let plan = makePlan("Alpha. Bravo. Charlie.")
        let result = try page(plan, budget: unbounded)
        let timings = evenTimings(result, secondsPerWord: 1)
        let timeline = TTSPageTimeline(page: result, pageTimings: [timings[0], timings[2]], rawDuration: 3)
        let third = plan.baseTime(segmentIndex: 2, utf16Offset: 0)

        XCTAssertEqual(timeline.baseElapsed(at: 1, in: plan), third / 2, accuracy: 1e-9)
        XCTAssertEqual(timeline.baseElapsed(at: 2, in: plan), third)
        XCTAssertEqual(timeline.baseElapsed(at: 3, in: plan), plan.estimatedDurationSec)
        assertStrictlyIncreasing(timeline, plan: plan)

        // Words that all start together, or past the end, never divide by zero.
        for start in [0.0, 3.0, 9.0] {
            let collapsed = timings.map { KokoroWordTiming(utf16Range: $0.utf16Range, startTime: start, endTime: start) }
            let degenerate = TTSPageTimeline(page: result, pageTimings: collapsed, rawDuration: 3)
            var last = 0.0
            for step in 0...30 {
                let value = degenerate.baseElapsed(at: Double(step) / 10, in: plan)
                XCTAssertTrue(value.isFinite)
                XCTAssertGreaterThanOrEqual(value, last)
                last = value
            }
            XCTAssertEqual(last, plan.estimatedDurationSec)
        }
    }

    private func assertStrictlyIncreasing(
        _ timeline: TTSPageTimeline,
        plan: TTSChapterPlan,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        var last = -TimeInterval.infinity
        for step in 0...200 {
            let value = timeline.baseElapsed(at: timeline.rawDuration * Double(step) / 200, in: plan)
            XCTAssertGreaterThan(value, last, "step \(step)", file: file, line: line)
            last = value
        }
    }
}

final class KokoroFrameBudgetTests: XCTestCase {
    func testEstimatedFramesScaleWithSpeedAndInvert() {
        let budget = KokoroFrameBudget()
        XCTAssertEqual(budget.openingMaxFrames, 160)
        XCTAssertEqual(budget.framesPerBaseSecond, 40)
        XCTAssertEqual(budget.estimatedFrames(baseSeconds: 4, speed: 1), 160)
        XCTAssertEqual(budget.estimatedFrames(baseSeconds: 4, speed: 2), 80)
        XCTAssertEqual(budget.estimatedFrames(baseSeconds: 4, speed: 0.5), 320)
        XCTAssertEqual(budget.estimatedFrames(baseSeconds: 1.01, speed: 1), 41)
        for speed: Float in [0.5, 1, 1.25, 2] {
            let seconds = budget.maxBaseSeconds(forFrames: 160, speed: speed)
            XCTAssertEqual(seconds, 4 * Double(speed), accuracy: 1e-9)
            XCTAssertEqual(budget.estimatedFrames(baseSeconds: seconds, speed: speed), 160)
        }
        XCTAssertEqual(budget.estimatedFrames(baseSeconds: 4, speed: 0), 0)
        XCTAssertEqual(budget.estimatedFrames(baseSeconds: .infinity, speed: 1), 0)
    }

    func testObserveConvergesClampsAndIgnoresBadInput() {
        var budget = KokoroFrameBudget()
        budget.observe(baseSeconds: 10, speed: 2, acousticFrames: 250)
        XCTAssertEqual(budget.framesPerBaseSecond, 43, accuracy: 1e-9)
        for _ in 0..<50 { budget.observe(baseSeconds: 10, speed: 2, acousticFrames: 250) }
        XCTAssertEqual(budget.framesPerBaseSecond, 50, accuracy: 1e-6)

        let settled = budget
        budget.observe(baseSeconds: 0.49, speed: 1, acousticFrames: 100)
        budget.observe(baseSeconds: 10, speed: 1, acousticFrames: 0)
        budget.observe(baseSeconds: 10, speed: 1, acousticFrames: -5)
        budget.observe(baseSeconds: 10, speed: 0, acousticFrames: 400)
        budget.observe(baseSeconds: .nan, speed: 1, acousticFrames: 400)
        budget.observe(baseSeconds: .infinity, speed: 1, acousticFrames: 400)
        XCTAssertEqual(budget, settled)

        for _ in 0..<60 { budget.observe(baseSeconds: 1, speed: 1, acousticFrames: 10_000) }
        XCTAssertEqual(budget.framesPerBaseSecond, 80, accuracy: 1e-6)
        for _ in 0..<60 { budget.observe(baseSeconds: 100, speed: 1, acousticFrames: 1) }
        XCTAssertEqual(budget.framesPerBaseSecond, 20, accuracy: 1e-6)
    }
}
