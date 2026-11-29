import Foundation
import XCTest
@testable import ReaderCore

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

    func testLookaheadTargetsCollectsNextTwoSpeakableSegmentsAcrossChapters() {
        let chapters = [
            makePlan(index: 0, texts: ["First.", "!!!", "Second."]),
            makePlan(index: 1, texts: ["Third.", "Fourth."]),
        ]

        let targets = TTSTextPlanner.lookaheadTargets(afterChapter: 0, segment: 0, count: 2, in: chapters)
        XCTAssertEqual(targets.count, 2)
        XCTAssertEqual(targets[0].chapter, 0)
        XCTAssertEqual(targets[0].segment, 2)
        XCTAssertEqual(targets[0].text, "Second.")
        XCTAssertEqual(targets[1].chapter, 1)
        XCTAssertEqual(targets[1].segment, 0)
        XCTAssertEqual(targets[1].text, "Third.")
    }
}
