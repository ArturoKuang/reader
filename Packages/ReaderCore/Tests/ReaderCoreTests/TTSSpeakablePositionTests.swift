import Foundation
import XCTest
@testable import ReaderCore
@testable import ReaderModels
@testable import ReaderFormats
@testable import ReaderStorage
@testable import ReaderAI
@testable import ReaderTTS
@testable import ReaderUpdater

final class TTSSpeakablePositionTests: XCTestCase {
    private func makePlan(index: Int, total: Int = 3, texts: [String]) -> TTSChapterPlan {
        let segments = texts.enumerated().map { segIdx, text in
            let utf16 = (text as NSString).length
            return TTSDocumentSegment(
                sentenceIndex: segIdx,
                text: text,
                wordRanges: [],
                locator: .web(sectionIndex: index, textOffset: 0, textLength: utf16)
            )
        }
        return TTSChapterPlan(chapterIndex: index, title: "Chapter \(index + 1)", totalChapters: total, segments: segments)
    }

    func testASentenceReadInClausesIsWholeAgain() {
        func part(_ sentence: Int, page: Int, _ start: Int, _ length: Int) -> TTSDocumentSegment {
            TTSDocumentSegment(
                sentenceIndex: sentence, text: String(repeating: "a", count: length), wordRanges: [],
                locator: .pdf(pageIndex: page, utf16Range: TTSUTF16Range(location: start, length: length))
            )
        }
        let plan = TTSChapterPlan(chapterIndex: 0, title: "", totalChapters: 1, segments: [
            part(0, page: 2, 0, 10), part(1, page: 2, 11, 20), part(1, page: 2, 32, 8), part(1, page: 3, 0, 5), part(2, page: 3, 6, 4),
        ])
        let whole = TTSSegmentLocator.pdf(pageIndex: 2, utf16Range: TTSUTF16Range(location: 11, length: 29))
        XCTAssertEqual(plan.sentence(at: 1), whole)
        XCTAssertEqual(plan.sentence(at: 2), whole)
        XCTAssertEqual(plan.sentence(at: 3), .pdf(pageIndex: 3, utf16Range: TTSUTF16Range(location: 0, length: 5)), "Only the part on this page can be selected")
        XCTAssertNil(plan.sentence(at: 5))
        XCTAssertEqual(makePlan(index: 1, texts: ["One."]).sentence(at: 0), .web(sectionIndex: 1, textOffset: 0, textLength: 4))
    }

    func testNextSpeakablePositionSkipsPunctuationAndEmptyChapters() {
        let chapters = [
            makePlan(index: 0, texts: ["...", "   ", "Hello world."]),
            makePlan(index: 1, texts: []),
            makePlan(index: 2, texts: ["---", "42 answers."]),
        ]

        let first = TTSTextPlanner.nextSpeakablePosition(chapter: 0, segment: 0, utf16Offset: 0, in: chapters)
        XCTAssertEqual(first?.chapter, 0)
        XCTAssertEqual(first?.segment, 2)
        XCTAssertEqual(first?.offset, 0)

        let afterFirst = TTSTextPlanner.nextSpeakablePosition(chapter: 0, segment: 2, utf16Offset: 12, in: chapters)
        XCTAssertEqual(afterFirst?.chapter, 2)
        XCTAssertEqual(afterFirst?.segment, 1)
        XCTAssertEqual(afterFirst?.offset, 0)

        let atEnd = TTSTextPlanner.nextSpeakablePosition(chapter: 2, segment: 1, utf16Offset: 11, in: chapters)
        XCTAssertNil(atEnd)
    }

    func testNextSpeakablePositionSnapsMidSurrogateAndClampsNegatives() {
        // "😀 hi" has UTF-16 length 5: surrogate pair at 0..1, space at 2, "hi" at 3..4
        let chapters = [makePlan(index: 0, texts: ["😀 hi"])]

        let midEmoji = TTSTextPlanner.nextSpeakablePosition(chapter: -1, segment: -2, utf16Offset: 1, in: chapters)
        XCTAssertEqual(midEmoji?.chapter, 0)
        XCTAssertEqual(midEmoji?.segment, 0)
        XCTAssertEqual(midEmoji?.offset, 0)

        let onlyPunctuationRemaining = TTSTextPlanner.nextSpeakablePosition(chapter: 0, segment: 0, utf16Offset: 5, in: chapters)
        XCTAssertNil(onlyPunctuationRemaining)
    }

    func testLookaheadPagesPlansAcrossChaptersAndRespectsIsolation() {
        let chapters = [
            makePlan(index: 0, texts: ["First.", "!!!", "Second sentence here."]),
            makePlan(index: 1, texts: ["Third sentence.", "Fourth sentence."]),
        ]
        guard let opening = TTSSynthesisPager.page(
            in: chapters[0], segmentIndex: 0, offset: 0,
            budget: TTSPageBudget(targetUTF16Length: 10, maxUTF16Length: 10, maxBaseSeconds: .infinity)
        ) else {
            return XCTFail("Expected opening page")
        }

        // Without isolation, chapter 1's two short sentences pack into one steady page.
        let combined = TTSTextPlanner.lookaheadPages(after: opening, count: 2, in: chapters)
        XCTAssertEqual(combined.count, 2)
        XCTAssertEqual(combined[0].chapterIndex, 0)
        XCTAssertEqual(combined[0].spans.map(\.segmentIndex), [2])
        XCTAssertEqual(combined[1].chapterIndex, 1)
        XCTAssertEqual(combined[1].spans.map(\.segmentIndex), [0, 1])

        // Isolating chapter 1 segment 0 keeps it as a single-segment page.
        let isolated = TTSTextPlanner.lookaheadPages(
            after: opening, count: 3, isolated: [1: [0]], in: chapters
        )
        XCTAssertEqual(isolated.count, 3)
        XCTAssertEqual(isolated[1].chapterIndex, 1)
        XCTAssertEqual(isolated[1].spans.map(\.segmentIndex), [0])
        XCTAssertEqual(isolated[2].chapterIndex, 1)
        XCTAssertEqual(isolated[2].spans.map(\.segmentIndex), [1])
    }
}
