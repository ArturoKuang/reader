import XCTest
@testable import ReaderCore
@testable import ReaderModels
@testable import ReaderFormats
@testable import ReaderStorage
@testable import ReaderAI
@testable import ReaderTTS
@testable import ReaderUpdater

final class TTSStartTests: XCTestCase {
    /// "the" appears three times in section 0 and once in section 1.
    private let first = "Alpha saw the cat. Beta fed the dog, and then the bird."
    private let second = "Gamma met the cat."

    private var chapters: [TTSChapterPlan] {
        TTSTextPlanner.planWeb(sections: [
            TTSTextPlanner.WebSectionSource(sectionIndex: 0, title: "One", text: first),
            TTSTextPlanner.WebSectionSource(sectionIndex: 1, title: "Two", text: second),
        ])
    }

    /// UTF-16 offsets of every occurrence of `word`.
    private func offsets(of word: String, in text: String) -> [Int] {
        let string = text as NSString
        var found: [Int] = []
        var from = 0
        while from < string.length {
            let range = string.range(of: word, range: NSRange(location: from, length: string.length - from))
            if range.location == NSNotFound { break }
            found.append(range.location)
            from = NSMaxRange(range)
        }
        return found
    }

    /// What playback would read first, from the target to the end of its segment.
    private func spoken(_ target: TTSSeekTarget?, in plans: [TTSChapterPlan]) -> String? {
        target.map { (plans[$0.chapterIndex].segments[$0.segmentIndex].text as NSString).substring(from: $0.charOffset) }
    }

    private func resolve(_ offset: Int, section: Int = 0) -> TTSSeekTarget? {
        TTSStartResolver.target(pageOrSection: section, utf16Offset: offset, in: chapters)
    }

    // MARK: Positions

    func testEachRepeatedWordResolvesToItsOwnOccurrence() {
        let all = offsets(of: "the", in: first)
        XCTAssertEqual(all.count, 4, "the three words, and the start of \"then\"")
        XCTAssertEqual(spoken(resolve(all[0]), in: chapters), "the cat.")
        XCTAssertEqual(spoken(resolve(all[1]), in: chapters), "the dog, and then the bird.")
        XCTAssertEqual(spoken(resolve(all[3]), in: chapters), "the bird.")
    }

    func testPositionBeatsTheFirstQuoteMatch() throws {
        let third = offsets(of: "the", in: first)[3]
        let quote = TTSQuoteAnchor(text: "the", pageOrSection: 0)
        let resolution = try XCTUnwrap(TTSStartResolver.resolve(
            .position(pageOrSection: 0, utf16Offset: third, fallback: quote), in: chapters
        ))
        XCTAssertEqual(spoken(resolution.target, in: chapters), "the bird.")
        XCTAssertFalse(resolution.isApproximate)
    }

    func testTheSectionDecidesWhichChapterIsRead() throws {
        let target = try XCTUnwrap(resolve(offsets(of: "the", in: second)[0], section: 1))
        XCTAssertEqual(target.chapterIndex, 1)
        XCTAssertEqual(spoken(target, in: chapters), "the cat.")
    }

    func testAnOffsetInsideAWordSnapsToItsStart() {
        let dog = offsets(of: "dog", in: first)[0]
        XCTAssertEqual(spoken(resolve(dog + 2), in: chapters), "dog, and then the bird.")
    }

    func testAnOffsetBetweenWordsSnapsToTheNextWord() {
        let dog = offsets(of: "dog", in: first)[0]
        XCTAssertEqual(spoken(resolve(dog - 1), in: chapters), "dog, and then the bird.")
    }

    func testTheGapBetweenSentencesStartsTheNextSentence() {
        let beta = offsets(of: "Beta", in: first)[0]
        let target = resolve(beta - 1)
        XCTAssertEqual(target?.segmentIndex, 1)
        XCTAssertEqual(target?.charOffset, 0)
    }

    func testTrailingPunctuationBelongsToTheLastWord() {
        XCTAssertEqual(spoken(resolve((first as NSString).length - 1), in: chapters), "bird.")
    }

    func testLeadingPunctuationStartsAtZero() {
        let plans = TTSTextPlanner.planWeb(sections: [.init(sectionIndex: 0, title: "", text: "“Quoted words” here.")])
        for offset in [0, 1, 3] {
            XCTAssertEqual(TTSStartResolver.target(pageOrSection: 0, utf16Offset: offset, in: plans)?.charOffset, 0)
        }
    }

    func testOffsetsAreUTF16() {
        let text = "😀😀 one two one."
        let plans = TTSTextPlanner.planWeb(sections: [.init(sectionIndex: 0, title: "", text: text)])
        let last = offsets(of: "one", in: text)[1]
        let target = TTSStartResolver.target(pageOrSection: 0, utf16Offset: last, in: plans)
        XCTAssertEqual(spoken(target, in: plans), "one.")
    }

    func testPDFPositionsAreRelativeToThePage() {
        let page = "A line about the sea\nand the sky over the sea."
        let plans = TTSTextPlanner.planPDF(
            pages: [.init(pageIndex: 0, text: "Cover."), .init(pageIndex: 1, text: page)], outline: []
        )
        let second = offsets(of: "sea", in: page)[1]
        let target = TTSStartResolver.target(pageOrSection: 1, utf16Offset: second, in: plans)
        XCTAssertEqual(spoken(target, in: plans), "sea.")
    }

    // MARK: Out of range

    func testANegativeOffsetStartsThePage() {
        XCTAssertEqual(resolve(-40), TTSSeekTarget(chapterIndex: 0, segmentIndex: 0, charOffset: 0))
    }

    func testAnOffsetPastTheTextHasNoPosition() {
        XCTAssertNil(resolve((first as NSString).length))
        XCTAssertNil(resolve(100_000))
    }

    func testAPageWithoutTextHasNoPosition() {
        XCTAssertNil(resolve(0, section: 7))
        XCTAssertNil(TTSStartResolver.target(pageOrSection: 0, utf16Offset: 0, in: []))
    }

    // MARK: Fallback

    func testAnUnusablePositionFallsBackToTheQuoteAndSaysSo() throws {
        let quote = TTSQuoteAnchor(text: "fed the dog", pageOrSection: 0)
        for offset in [Int?.none, 100_000] {
            let resolution = try XCTUnwrap(TTSStartResolver.resolve(
                .position(pageOrSection: 0, utf16Offset: offset, fallback: quote), in: chapters
            ))
            XCTAssertEqual(spoken(resolution.target, in: chapters), "fed the dog, and then the bird.")
            XCTAssertTrue(resolution.isApproximate)
        }
    }

    func testAnUnusablePositionWithoutAQuoteResolvesToNothing() {
        XCTAssertNil(TTSStartResolver.resolve(.position(pageOrSection: 0, utf16Offset: nil, fallback: nil), in: chapters))
        let unknown = TTSQuoteAnchor(text: "zebra")
        XCTAssertNil(TTSStartResolver.resolve(.position(pageOrSection: 9, utf16Offset: 0, fallback: unknown), in: chapters))
    }

    func testAnExactQuoteIsNotApproximate() throws {
        let resolution = try XCTUnwrap(TTSStartResolver.resolve(.quote(.init(text: "Gamma met")), in: chapters))
        XCTAssertEqual(resolution.target.chapterIndex, 1)
        XCTAssertFalse(resolution.isApproximate)
    }

    func testAPartialOrPageOnlyQuoteIsApproximate() throws {
        let partial = TTSQuoteAnchor(text: "Beta fed the elephant")
        XCTAssertEqual(TTSStartResolver.resolve(.quote(partial), in: chapters)?.isApproximate, true)
        let pageOnly = TTSQuoteAnchor(text: "zebra", pageOrSection: 1)
        let resolution = try XCTUnwrap(TTSStartResolver.resolve(.quote(pageOnly), in: chapters))
        XCTAssertEqual(resolution.target, TTSSeekTarget(chapterIndex: 1, segmentIndex: 0, charOffset: 0))
        XCTAssertTrue(resolution.isApproximate)
    }

    func testViewportAndLocationAnchors() {
        XCTAssertNil(TTSStartResolver.resolve(.viewport, in: chapters))
        let resolution = TTSStartResolver.resolve(.location(chapterIndex: 1, segmentIndex: 0, utf16Offset: 6), in: chapters)
        XCTAssertEqual(resolution?.target, TTSSeekTarget(chapterIndex: 1, segmentIndex: 0, charOffset: 6))
        XCTAssertEqual(resolution?.isApproximate, false)
    }

    // MARK: Verifying a view's offsets

    func testAMatchingOffsetIsAccepted() {
        let page = "one two\nthree two"
        XCTAssertEqual(TTSStartResolver.verifiedOffset(14, of: "two", in: page), 14)
        // Selections and page text disagree about line breaks.
        XCTAssertEqual(TTSStartResolver.verifiedOffset(4, of: "two three", in: page), 4)
        XCTAssertEqual(TTSStartResolver.verifiedOffset(7, of: "three", in: page), 7)
    }

    func testADriftedOrOutOfRangeOffsetIsRejected() {
        let page = "one two\nthree two"
        XCTAssertNil(TTSStartResolver.verifiedOffset(13 - 1, of: "two", in: page))
        XCTAssertNil(TTSStartResolver.verifiedOffset(-1, of: "one", in: page))
        XCTAssertNil(TTSStartResolver.verifiedOffset((page as NSString).length, of: "two", in: page))
        XCTAssertNil(TTSStartResolver.verifiedOffset(14, of: "two three", in: page))
        XCTAssertNil(TTSStartResolver.verifiedOffset(0, of: "  \n", in: page))
    }

    // MARK: Toggle

    private final class Pane {}

    func testTheToggleComparesPaneAndPositionNotJustWords() {
        let left = Pane()
        let right = Pane()
        func key(_ pane: Pane, _ section: Int, _ offset: Int) -> TTSStartKey {
            TTSStartKey(pane: ObjectIdentifier(pane), position: .init(pageOrSection: section, utf16Offset: offset), text: "the")
        }
        let started = key(left, 0, 10)
        XCTAssertTrue(TTSStartKey.toggleStops(isActive: true, selected: key(left, 0, 10), started: started))
        for elsewhere in [key(left, 0, 40), key(left, 1, 10), key(right, 0, 10)] {
            XCTAssertFalse(TTSStartKey.toggleStops(isActive: true, selected: elsewhere, started: started))
        }
    }

    func testTheToggleStopsWithNoSelectionAndStartsWhenIdle() {
        let key = TTSStartKey(pane: ObjectIdentifier(self), position: nil, text: "words")
        XCTAssertTrue(TTSStartKey.toggleStops(isActive: true, selected: nil, started: key))
        XCTAssertFalse(TTSStartKey.toggleStops(isActive: false, selected: nil, started: key))
        XCTAssertFalse(TTSStartKey.toggleStops(isActive: false, selected: key, started: key))
        XCTAssertFalse(TTSStartKey.toggleStops(isActive: true, selected: key, started: nil))
    }

    func testWithoutPositionsTheWordsDecide() {
        let pane = ObjectIdentifier(self)
        let started = TTSStartKey(pane: pane, position: nil, text: "words")
        XCTAssertTrue(started.isSameSpot(as: TTSStartKey(pane: pane, position: nil, text: "words")))
        XCTAssertFalse(started.isSameSpot(as: TTSStartKey(pane: pane, position: nil, text: "other")))
        let placed = TTSStartKey(pane: pane, position: .init(pageOrSection: 0, utf16Offset: 0), text: "words")
        XCTAssertFalse(started.isSameSpot(as: placed))
    }

    // MARK: Scrubber

    func testAScrubberCommitStaysInTheChapterTheDragBeganIn() {
        let plans = chapters
        let target = TTSTimeEstimator.seek(toFraction: 0, chapterIndex: 0, in: plans)
        XCTAssertEqual(target?.chapterIndex, 0)
        XCTAssertEqual(target?.segmentIndex, 0)
        XCTAssertEqual(TTSTimeEstimator.seek(toFraction: 1, chapterIndex: 1, in: plans)?.chapterIndex, 1)
        XCTAssertNil(TTSTimeEstimator.seek(toFraction: 0.5, chapterIndex: 2, in: plans))
    }
}
