import AppKit
import PDFKit
import ReaderCore
import SwiftUI
import WebKit
import XCTest
@testable import Reader

/// The reader's own notes on the page: lines under the words, dots, kept words, marks where an
/// earlier note comes up again, and connections between notes.
final class NotesOnThePageTests: XCTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        AppTestHarness.closeAllOpenDocuments()
        AppTestHarness.resetIsolatedAppState()
    }

    override func tearDownWithError() throws {
        AppTestHarness.closeAllOpenDocuments()
        AppTestHarness.resetIsolatedAppState()
        try super.tearDownWithError()
    }

    private static let filler = (0..<14).map { _ in
        "The harbour town kept its records in a long wooden drawer. Every spring the clerk copied the oldest pages. Visitors rarely asked to see them. The lamp above the desk burned until the ferry left."
    }.joined(separator: "\n\n")

    private static let sentence = "Two canine animals, in a time of dearth, may be truly said to struggle with each other."
    private static let argument = "Population doubles when nothing checks it. Food grows only by addition. The gap between them widens every year."
    private static let later = "Whatever the food of a country, its population doubles past it."

    private static let book = """
    # Struggle

    I should premise that I use this term in a large sense. \(sentence)

    \(argument)

    \(filler)

    \(later)
    """

    private func open(_ name: String, _ text: String) throws -> (session: ReaderSession, window: ReaderWindowController, web: WebDocumentContainerViewController) {
        let url = try AppTestHarness.scratchRoot().appendingPathComponent("cases/notes-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let file = url.appendingPathComponent(name)
        try text.write(to: file, atomically: true, encoding: .utf8)
        let seq = AppEnvironment.current.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: file)
        XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: file.path))
        wc.window?.setContentSize(NSSize(width: 1240, height: 800))
        let web = try XCTUnwrap(wc.webController)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { web.spineLoaded })
        return (try XCTUnwrap(doc.session), wc, web)
    }

    private func selection(_ text: String, page: Int? = nil) -> SelectionContext {
        SelectionContext(text: text, page: page, cfi: nil, section: nil, prefix: "", suffix: "", sentence: text, rects: [], ttsStart: nil)
    }

    private func count(_ selector: String, in web: WebDocumentContainerViewController) -> Int {
        guard let webView = web.webView else { return -1 }
        return (try? AppTestHarness.evaluateJS("document.querySelectorAll('\(selector)').length", in: webView) as? Int) ?? -1
    }

    private func click(_ selector: String, in web: WebDocumentContainerViewController) throws {
        let script = "getSelection().removeAllRanges(); { const mark = document.querySelector('\(selector)'); mark.scrollIntoView({block: 'center'}); mark.click(); }"
        _ = try AppTestHarness.evaluateJS(script, in: try XCTUnwrap(web.webView))
    }

    private func shownPeek(_ wc: ReaderWindowController) -> NotePeek? {
        guard let popover = wc.notePeek, popover.isShown else { return nil }
        return (popover.contentViewController as? NSHostingController<NotePeek>)?.rootView
    }

    private func body(of id: String, in session: ReaderSession) -> String { session.notes.first { $0.id == id }?.body ?? "" }

    func testAnEarlierNoteFitsThePopoverEvenWithAFullPageOfText() {
        func measured(_ body: String, word: String? = nil) -> CGSize {
            let note = EarlierNote(id: "n_earlier", bookTitle: "Struggle", bookPath: "/Struggle.md",
                                   fingerprint: "test", quote: Self.sentence, body: body, word: word)
            let view = NSHostingView(rootView: NotePeek(note: note, here: "test", open: { _ in }))
            return view.fittingSize
        }
        let short = measured("A single idea.")
        XCTAssertGreaterThan(short.height, 100)
        XCTAssertLessThan(short.height, 330)
        for large in [measured(Self.filler), measured(Self.filler, word: "dearth")] {
            XCTAssertGreaterThan(large.height, short.height)
            XCTAssertLessThanOrEqual(large.height, 550)
            XCTAssertLessThanOrEqual(large.width, 400)
        }
    }

    func testPageKeysReadALongPreviewWithoutClickingOrMovingTheBook() throws {
        let (session, wc, web) = try open("Struggle.md", Self.book)
        let book = try XCTUnwrap(web.webView)
        let note = EarlierNote(id: "n_long", bookTitle: "Struggle", bookPath: "/Struggle.md",
                               fingerprint: session.fingerprint, quote: Self.sentence, body: Self.filler)
        wc.peek(note, in: web, relativeTo: NSRect(x: 400, y: 250, width: 30, height: 18), of: book)
        defer { wc.notePeek?.close() }
        let host = try XCTUnwrap(wc.notePeek?.contentViewController?.view)
        func scroller(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for child in view.subviews {
                if let found = scroller(child) { return found }
            }
            return nil
        }
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 3) {
            guard let responder = host.window?.firstResponder as? NSView else { return false }
            return responder.isDescendant(of: host) && scroller(host) != nil
        })
        let window = try XCTUnwrap(host.window)
        let scroll = try XCTUnwrap(scroller(host))
        func send(_ key: Int, code: UInt16) throws {
            let value = String(try XCTUnwrap(UnicodeScalar(key)))
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [.function], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: value,
                charactersIgnoringModifiers: value, isARepeat: false, keyCode: code))
            window.sendEvent(event)
        }
        let initial = try XCTUnwrap(AppTestHarness.evaluateJS("scrollY", in: book) as? Double)
        let top = scroll.documentVisibleRect.minY
        try send(NSPageDownFunctionKey, code: 121)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) { abs(scroll.documentVisibleRect.minY - top) > 100 })
        try send(NSEndFunctionKey, code: 119)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) { abs(scroll.documentVisibleRect.minY - top) > 600 })
        try send(NSHomeFunctionKey, code: 115)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) { abs(scroll.documentVisibleRect.minY - top) < 1 })
        XCTAssertEqual(try AppTestHarness.evaluateJS("scrollY", in: book) as? Double, initial)
    }

    func testReentryKeepsTheAnswerOutOfTheMarginButLeavesOtherNotesInPlace() throws {
        let (session, _, web) = try open("Recall.md", Self.book)
        let webView = try XCTUnwrap(web.webView)
        session.addNote(to: selection(Self.sentence), body: "First thought", ai: false, provider: nil)
        session.addNote(to: selection(Self.argument), body: "Another thought", ai: false, provider: nil)
        // Timestamps can be tied in a test. Make the order explicit and
        // different from the order of the passages in the book.
        session.package.notes.notes[0].updated = "2026-01-01T00:00:00Z"
        session.package.notes.notes[1].updated = "2026-01-02T00:00:00Z"
        func visibleCards() -> Int {
            let script = "[...document.querySelectorAll('.reader-margin-note')].filter(el => getComputedStyle(el).visibility === 'visible').length"
            return (try? AppTestHarness.evaluateJS(script, in: webView) as? Int) ?? -1
        }
        func edge() throws -> Double {
            try XCTUnwrap(AppTestHarness.evaluateJS("document.querySelector('p').getBoundingClientRect().left", in: webView) as? Double)
        }
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { visibleCards() == 2 })
        let x = try edge()
        let notes = session.notes
        session.learning.showReentryCue()
        XCTAssertEqual(session.learning.reentryNote?.id, notes[1].id)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 3) { visibleCards() == 1 })
        session.learning.startReentryRecall()
        XCTAssertTrue(session.showMarginNotes)
        XCTAssertEqual(visibleCards(), 1)
        XCTAssertEqual(try edge(), x, accuracy: 1)
        session.learning.dismissReentry()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 3) { visibleCards() == 2 })
        XCTAssertEqual(try edge(), x, accuracy: 1)
        XCTAssertEqual(session.notes, notes)
    }

    func testNotesAndKeptWordsAreMarkedOnAWebPage() throws {
        let (session, wc, web) = try open("Struggle.md", Self.book)
        XCTAssertTrue(session.showMarginNotes, "Notes are shown beside the page from the start")
        XCTAssertEqual(count("#reader-margin-layer", in: web), 0, "An empty lane would only take room")

        session.addNote(to: selection(Self.sentence), body: "Rivals, not a fight.", ai: false, provider: nil)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { count("span.reader-hl-note.reader-noted", in: web) == 1 })
        XCTAssertTrue(session.highlights.isEmpty, "A note underlines its words without coloring them")
        XCTAssertEqual(count(".reader-margin-note", in: web), 1)

        session.addNote(to: selection(Self.argument), body: "The gap is the point.", ai: false, provider: nil)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { count(".reader-margin-note", in: web) == 2 })
        XCTAssertEqual(count("span.reader-hl-dot.reader-noted", in: web), 0, "A whole paragraph is not underlined")
        XCTAssertEqual(count(".reader-square:not(.reader-echo)", in: web), 0, "Its card is already in the margin")
        wc.showMarginNotes(nil)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { count(".reader-square:not(.reader-echo)", in: web) == 1 })
        XCTAssertEqual(count(".reader-margin-note", in: web), 0)

        session.keepWord("dearth", meaning: "A shortage.", here: "", partOfSpeech: "noun", provider: "Test", selection: selection("dearth"))
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { count("span.reader-hl-note span.reader-hl-word", in: web) == 1 })
        try click("span.reader-hl-word", in: web)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { shownPeek(wc)?.note.word == "dearth" })
        let peek = try XCTUnwrap(shownPeek(wc))
        XCTAssertNil(peek.open, "The reader is already at the word")
        try XCTUnwrap(peek.remove)()
        XCTAssertTrue(session.words.isEmpty)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { count("span.reader-hl-word", in: web) == 0 })
    }

    func testAnEarlierNoteComesBackAndOpensWhereItWasWritten() throws {
        let (first, firstWindow, _) = try open("Malthus.md", "# Growth\n\nPopulation doubles every generation while food does not.\n\n" + Self.filler)
        first.addNote(to: selection("Population doubles every generation while food does not."), body: "Population outruns food.", ai: false, provider: nil)
        try first.saveNow()
        AppTestHarness.closeDocument(firstWindow.document as? ReaderDocument, windowController: firstWindow)

        let (session, wc, web) = try open("Struggle.md", Self.book)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { count(".reader-echo", in: web) == 1 }, "Each earlier note comes back once")
        XCTAssertEqual(session.echoes.map(\.note.bookTitle), ["Malthus"])
        try click(".reader-echo", in: web)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { shownPeek(wc) != nil })
        let peek = try XCTUnwrap(shownPeek(wc))
        XCTAssertEqual(peek.note.body, "Population outruns food.")
        XCTAssertNil(peek.remove, "Another book's note is only read here")

        let hidden = "getComputedStyle(document.querySelector('.reader-echo')).visibility"
        web.beginHelp(selection(Self.sentence)) { _ in }
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { (try? AppTestHarness.evaluateJS(hidden, in: web.webView!)) as? String == "hidden" })
        web.endHelp()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { (try? AppTestHarness.evaluateJS(hidden, in: web.webView!)) as? String == "visible" })
        try XCTUnwrap(peek.open)(peek.note)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { wc.readingPanes.count == 2 }, "The other book opens beside this one")
    }

    func testAPDFShowsTheSameMarks() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let staged = try AppTestHarness.stageBook(try XCTUnwrap(manifest.book(id: "pdf-text-10p")), mode: .sidecar, paths: paths, caseName: "notes-pdf")
        defer { AppTestHarness.closeAllOpenDocuments(); staged.cleanup() }
        let seq = AppEnvironment.current.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL)
        let session = try XCTUnwrap(doc.session)
        let pdf = try XCTUnwrap(wc.pdfController)
        XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: staged.bookFileURL.path))
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { pdf.didFinishOpeningLayout && !session.viewRestorePending })
        let page = try XCTUnwrap(pdf.pdfView.document?.page(at: 2))
        let text = try XCTUnwrap(page.string)
        let sentence = String(text[try XCTUnwrap(text.range(of: "brown")).lowerBound..<(try XCTUnwrap(text.range(of: "lazy")).upperBound)])
        wc.reveal(ReadingPosition(page: 3))
        func lines() -> Int { page.annotations.filter { $0 is NoteLineAnnotation }.count }

        XCTAssertEqual(pdf.pdfView.frame.maxX, pdf.view.bounds.maxX, accuracy: 2, "No lane before there is a note")
        session.addNote(to: selection(sentence, page: 3), body: "An animal at speed.", ai: false, provider: nil)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { pdf.view.layoutSubtreeIfNeeded(); return lines() >= 1 && pdf.overlay.visibleCardCount == 1 })
        let noted = lines()
        let pageWidth = pdf.pdfView.frame.width
        session.learning.showReentryCue()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 3) { pdf.view.layoutSubtreeIfNeeded(); return pdf.overlay.visibleCardCount == 0 })
        XCTAssertEqual(pdf.pdfView.frame.width, pageWidth, accuracy: 1)
        XCTAssertEqual(lines(), noted)
        session.learning.dismissReentry()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 3) { pdf.view.layoutSubtreeIfNeeded(); return pdf.overlay.visibleCardCount == 1 })
        wc.showMarginNotes(nil)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 3) { pdf.view.layoutSubtreeIfNeeded(); return pdf.overlay.visibleDotCount == 1 })
        let dot = try XCTUnwrap(pdf.overlay.subviews.compactMap { $0 as? PageMarkView }.first)
        XCTAssertEqual(dot.accessibilityLabel(), "Your note: An animal at speed.")
        session.learning.showReentryCue()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) { dot.accessibilityLabel() == "Your note" })
        XCTAssertEqual(dot.toolTip, "Your note")
        session.learning.dismissReentry()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) { dot.accessibilityLabel() == "Your note: An animal at speed." })
        wc.showMarginNotes(nil)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 3) { pdf.view.layoutSubtreeIfNeeded(); return pdf.overlay.visibleCardCount == 1 })
        session.keepWord("lazy", meaning: "Unwilling to move.", here: "", partOfSpeech: "adjective", provider: "Test", selection: selection("lazy", page: 3))
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { lines() == noted + 1 })
        let word = try XCTUnwrap(page.annotations.last { $0 is NoteLineAnnotation })
        let point = pdf.pdfView.convert(NSPoint(x: word.bounds.midX, y: word.bounds.midY), from: page)
        XCTAssertEqual(pdf.keptWord(atViewPoint: point)?.note.word, "lazy")
        XCTAssertEqual(pdf.pdfView.onClickWordAt?(point), true)
        XCTAssertEqual(shownPeek(wc)?.note.word, "lazy")
        wc.notePeek?.close()
        try staged.hashGuard.verify()
    }

    /// A PDF with one paragraph on each page.
    private func writePDF(_ pages: [String]) throws -> URL {
        let folder = try AppTestHarness.scratchRoot().appendingPathComponent("cases/notes-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("Origin.pdf")
        var box = CGRect(x: 0, y: 0, width: 460, height: 640)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        for page in pages {
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            NSAttributedString(string: page, attributes: [.font: NSFont(name: "Georgia", size: 13) as Any]).draw(in: box.insetBy(dx: 60, dy: 60))
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }

    @MainActor
    func testAnEarlierNoteComesBackInAPDF() throws {
        let (first, firstWindow, _) = try open("Malthus.md", "# Growth\n\nPopulation doubles every generation while food does not.\n\n" + Self.filler)
        first.addNote(to: selection("Population doubles every generation while food does not."), body: "Population outruns food.", ai: false, provider: nil)
        try first.saveNow()
        AppTestHarness.closeDocument(firstWindow.document as? ReaderDocument, windowController: firstWindow)

        let filler = Self.filler.components(separatedBy: "\n\n")[0]
        let (doc, wc) = try AppTestHarness.openDocument(at: try writePDF([filler, "\(filler) \(Self.later) \(filler)", filler]))
        let session = try XCTUnwrap(doc.session)
        let pdf = try XCTUnwrap(wc.pdfController)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { session.echoes.count == 1 && pdf.didFinishOpeningLayout && !session.viewRestorePending })
        XCTAssertEqual(session.echoes.first?.place, 2)
        XCTAssertEqual(pdf.overlay.visibleEchoCount, 0, "Not on the first page")
        wc.reveal(ReadingPosition(page: 2))
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { pdf.view.layoutSubtreeIfNeeded(); return pdf.overlay.visibleEchoCount == 1 })
        let mark = try XCTUnwrap(pdf.overlay.subviews.compactMap { $0 as? PageMarkView }.first)
        let page = try XCTUnwrap(pdf.pdfView.document?.page(at: 1))
        let line = try XCTUnwrap(PDFStoredRects.lines(of: Self.later, on: page).first)
        let lineOnScreen = pdf.overlay.convert(pdf.pdfView.convert(line, from: page), from: pdf.pdfView)
        XCTAssertEqual(mark.frame.midY, lineOnScreen.midY, accuracy: 3)
        XCTAssertLessThan(mark.frame.maxX, pdf.overlay.convert(pdf.pdfView.convert(NSPoint(x: 60, y: 0), from: page), from: pdf.pdfView).x + 1, "Beside the text, never on it")
        mark.onHover?(true)
        XCTAssertFalse(pdf.helpOverlay.wash.isEmpty)
        mark.onHover?(false)
        XCTAssertTrue(pdf.helpOverlay.wash.isEmpty)
        XCTAssertTrue(mark.accessibilityPerformPress())
        XCTAssertEqual(shownPeek(wc)?.note.body, "Population outruns food.")
        wc.notePeek?.close()
        pdf.setTTSBottomInset(80)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { pdf.view.layoutSubtreeIfNeeded(); return pdf.overlay.visibleEchoCount == 0 }, "Listening has the page to itself")
    }

    func testConnectingTwoNotesIsWrittenInOneAndShownInBoth() throws {
        let (session, wc, web) = try open("Struggle.md", Self.book)
        session.addNote(to: selection(Self.argument), body: "The gap is the point.", ai: false, provider: nil)
        session.addNote(to: selection(Self.sentence), body: "Rivals, not a fight.", ai: false, provider: nil)
        let ids = session.notes.map(\.id)
        XCTAssertEqual(ids.count, 2)
        let (other, one) = (ids[0], ids[1])
        session.openAnnotation(one)
        let host = try XCTUnwrap(web.noteHostView)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { wc.notePopover.activeID(in: host) == one })
        func button(_ id: AccessibilityID) -> NSButton? {
            func search(_ view: NSView) -> NSButton? {
                if let button = view as? NSButton, button.accessibilityIdentifier() == id.rawValue { return button }
                return view.subviews.lazy.compactMap(search).first
            }
            return search(wc.paneHost.view)
        }
        func list() -> ConnectList? { (wc.notePopover.connectPopover?.contentViewController as? NSHostingController<ConnectList>)?.rootView }
        try XCTUnwrap(button(.notePopoverConnectButton)).performClick(nil)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { list() != nil })
        let choices = try XCTUnwrap(list())
        XCTAssertEqual(choices.notes.map(\.id), [other], "A note is never connected to itself")
        XCTAssertTrue(choices.toggle(choices.notes[0]))
        XCTAssertTrue(body(of: one, in: session).contains("↔ [The gap is the point.](reader://open"))
        XCTAssertFalse(body(of: other, in: session).contains("↔"))
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { button(.notePopoverConnectedNote) != nil })

        let edit = try XCTUnwrap(button(.notePopoverEditButton))
        edit.performClick(nil)
        let editor = try XCTUnwrap(wc.window?.firstResponder as? NSTextView)
        XCTAssertEqual(editor.string, "Rivals, not a fight.", "The link itself is never shown")
        editor.insertText("Rivals for food.", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        edit.performClick(nil)
        XCTAssertEqual(NoteText(body(of: one, in: session)).words, "Rivals for food.")
        XCTAssertEqual(NoteText(body(of: one, in: session)).connections.map(\.noteID), [other], "Editing keeps the connection")
        wc.notePopover.closeIfShown()

        // From the other end, the connection is taken out of the note it is written in.
        session.openAnnotation(other)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { wc.notePopover.activeID(in: host) == other && button(.notePopoverConnectedNote) != nil })
        try XCTUnwrap(button(.notePopoverConnectButton)).performClick(nil)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { list()?.notes.map(\.id) == [one] })
        let back = try XCTUnwrap(list())
        XCTAssertEqual(back.connected.count, 1)
        XCTAssertTrue(back.toggle(back.notes[0]))
        XCTAssertEqual(body(of: one, in: session), "Rivals for food.")
        wc.notePopover.closeIfShown()
        try session.saveNow()
        let stored = try AppEnvironment.current.fs.readString(Paths.join(session.directory, "notes.md"))
        XCTAssertFalse(stored.contains("↔"))
    }
}
