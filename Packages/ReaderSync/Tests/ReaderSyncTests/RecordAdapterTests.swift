import XCTest
import ReaderCore
import ReaderSync

final class RecordAdapterTests: XCTestCase {
    func testWordIdIsDeterministic() {
        XCTAssertEqual(RecordAdapter.wordId(for: " Café "), "w_café")
        XCTAssertEqual(RecordAdapter.wordId(for: "ICE CREAM"), "w_ice cream")
        XCTAssertEqual(RecordAdapter.wordId(for: "Café"), RecordAdapter.wordId(for: "café"))
    }

    func testNoteIdReusesHighlightIdInPayload() {
        let highlight = HighlightEntry(id: "h_abc", color: 2, quote: "hello", noteID: "h_abc")
        let note = NoteEntry(id: "h_abc", quote: "hello", body: "a thought")
        let highlightPayload = RecordAdapter.highlightPayload(highlight)
        let notePayload = RecordAdapter.notePayload(note, highlightId: highlight.id)
        XCTAssertEqual(highlightPayload.string("noteId"), "h_abc")
        XCTAssertEqual(notePayload.string("highlightId"), "h_abc")
        XCTAssertEqual(note.id, highlight.id)
    }

    func testWordPayloadOmitsLookups() {
        let lookup = LookupEntry(id: "l_1", quote: "q", sentence: "s", date: "2026-11-26")
        let word = WordEntry(id: "w_test", word: "test", definition: "a trial", lookups: [lookup])
        let payload = RecordAdapter.wordPayload(word)
        XCTAssertNil(payload["lookups"])
        XCTAssertEqual(payload.string("word"), "test")
        let lookupPayload = RecordAdapter.lookupPayload(lookup, wordId: word.id)
        XCTAssertEqual(lookupPayload.string("wordId"), "w_test")
    }

    func testEPUBPositionIsChapterStartOnly() {
        let cfi = EPUBCFI.make(spineIndex: 2, start: 10, end: 20).value
        let payload = RecordAdapter.positionPayload(bookId: "sha256:ff", deviceId: "dev1", locator: .epub(cfi: cfi, progression: 0.42))
        let locator = payload.object("locator")
        XCTAssertEqual(locator?.string("format"), "epub")
        XCTAssertEqual(locator?.string("cfi"), "epubcfi(/6/6!)")
        XCTAssertNil(locator?["progression"])
        XCTAssertEqual(SyncLocator.parse(fromPositionPayload: payload), .epub(cfi: "epubcfi(/6/6!)", progression: nil))
        XCTAssertTrue(EPUBPosition.sameChapter(cfi, "epubcfi(/6/6!)"))
        XCTAssertFalse(EPUBPosition.sameChapter(cfi, "epubcfi(/6/4!)"))
    }

    func testPDFPositionKeepsPageAndPoint() {
        let payload = RecordAdapter.positionPayload(bookId: "sha256:ff", deviceId: "dev1", locator: .pdf(page: 12, point: PDFPoint(x: 10, y: 20)))
        let locator = payload.object("locator")
        XCTAssertEqual(locator?.string("format"), "pdf")
        XCTAssertEqual(locator?.int("page"), 12)
        let point = locator?.object("point")
        XCTAssertEqual(point?.double("x"), 10)
        XCTAssertEqual(point?.double("y"), 20)
        XCTAssertEqual(SyncLocator.parse(fromPositionPayload: payload), .pdf(page: 12, point: PDFPoint(x: 10, y: 20)))
    }

    func testMarkdownPositionNormalizesAnchorAndClampsProgression() {
        let anchor = MarkdownAnchor.make(sectionIndex: 2, anchorID: "architecture", start: 14, end: 52).rawValue
        let payload = RecordAdapter.positionPayload(
            bookId: "sha256:ff",
            deviceId: "dev1",
            locator: .markdown(anchor: anchor, progression: 1.5)
        )
        let locator = payload.object("locator")
        XCTAssertEqual(locator?.string("format"), "markdown")
        XCTAssertEqual(locator?.string("anchor"), "mdloc(s=2,a=architecture)")
        XCTAssertEqual(locator?.double("progression"), 1.0)
        XCTAssertEqual(
            SyncLocator.parse(fromPositionPayload: payload),
            .markdown(anchor: "mdloc(s=2,a=architecture)", progression: 1.0)
        )
        XCTAssertTrue(MarkdownPosition.sameSection(anchor, "mdloc(s=2,a=architecture)"))
        XCTAssertFalse(MarkdownPosition.sameSection(anchor, "mdloc(s=1,a=intro)"))
    }

    func testHighlightRoundTripRects() {
        let entry = HighlightEntry(id: "h_1", color: 3, page: 4, quote: "q", prefix: "p", suffix: "s", rects: [[1, 2, 3, 4]])
        let payload = RecordAdapter.highlightPayload(entry)
        let back = RecordAdapter.highlight(from: payload, id: "h_1")
        XCTAssertEqual(back.color, 3)
        XCTAssertEqual(back.page, 4)
        XCTAssertEqual(back.rects, [[1, 2, 3, 4]])
    }
}
