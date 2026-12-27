import AppKit
import AVFoundation
import Foundation
import PDFKit
import ReaderCore
import ReaderTestSupport
import WebKit
import XCTest
@testable import Reader

/// Read Aloud against the real panes. Nothing here waits on Kokoro: test mode is
/// system-voice only, and every test stops the engine before speech could begin.
final class TTSIntegrationTests: XCTestCase {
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

    // MARK: - PDF

    /// PDF-01 and PDF-10: a click seeks and drops a retained selection; a drag still selects.
    @MainActor
    func testPDFClickSeeksAndClearsSelectionWhileDragStillSelects() throws {
        let opened = try openCorpusBook(id: "pdf-text-10p", caseName: "tts-pdf-click")
        defer { opened.close() }
        let wc = opened.wc, session = opened.session
        let pdf = try XCTUnwrap(wc.pdfController)
        let pdfView = pdf.pdfView
        let document = try XCTUnwrap(pdfView.document)
        // Page 3 is the one with a full line: "The quick brown fox jumps over the lazy dog."
        let page = try XCTUnwrap(document.page(at: 2))
        wc.window?.makeKeyAndOrderFront(nil)
        pdfView.go(to: page)
        pdfView.layoutSubtreeIfNeeded()
        AppTestHarness.drainRunLoop(cycles: 2)

        let words = wordRanges(in: page.string ?? "")
        guard words.count >= 12 else { return XCTFail("Page 3 should hold 12 words, got \(words.count)") }
        let selected = NSRange(location: words[3].location, length: NSMaxRange(words[5]) - words[3].location)
        let clickWord = words[10]
        let inside = try viewCenter(of: words[4], on: page, in: pdfView)
        let target = try viewCenter(of: clickWord, on: page, in: pdfView)

        // A retained passage, captured the way a finished drag captures it.
        pdfView.setCurrentSelection(page.selection(for: selected), animate: false)
        pdf.captureSelection(showBar: true)
        XCTAssertNotNil(session.selection)
        XCTAssertTrue(pdf.selectionContains(inside), "PDF-10: a point on the selection is inside it")
        XCTAssertFalse(pdf.selectionContains(target), "PDF-10: a point elsewhere must not reuse the selection")

        pdf.ttsSessionActive = true
        var seeks: [NSPoint] = []
        // Measure the word where it is at the moment of the seek; layout can settle after `target` was taken.
        var wordAtSeek: NSPoint?
        let realSeek = pdfView.onTTSClickSeek
        pdfView.onTTSClickSeek = { point in
            seeks.append(point)
            wordAtSeek = try? self.viewCenter(of: clickWord, on: page, in: pdfView)
            realSeek?(point)
        }

        sendMouse([(.leftMouseDown, target), (.leftMouseUp, target)], to: pdfView)

        XCTAssertEqual(seeks.count, 1, "A click while listening must seek")
        if let seek = seeks.first {
            let word = try XCTUnwrap(wordAtSeek, "The clicked word must be measurable at the moment of the seek")
            XCTAssertLessThanOrEqual(hypot(seek.x - word.x, seek.y - word.y), 4.0)
        }
        XCTAssertTrue(pdfView.currentSelection?.string?.isEmpty ?? true, "The retained selection must be cleared")
        XCTAssertNil(session.selection)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 1) { !wc.helpCard.isShowing }, "Help must not be offered for a seek")
        let key = try XCTUnwrap(wc.ttsStartKey, "The seek must reach ReaderWindowController.startReading")
        let clickedText = ((page.string ?? "") as NSString).substring(with: clickWord)
        XCTAssertEqual(key.text, clickedText)
        XCTAssertEqual(key.position?.pageOrSection, 2)
        XCTAssertEqual(key.position?.utf16Offset, clickWord.location)
        wc.tts.stop()

        // A drag longer than the 6 pt slop is a selection, even while listening.
        let dragFrom = try viewCenter(of: words[6], on: page, in: pdfView)
        let dragTo = try viewCenter(of: words[9], on: page, in: pdfView)
        XCTAssertGreaterThan(hypot(dragTo.x - dragFrom.x, dragTo.y - dragFrom.y), 6)
        let middle = NSPoint(x: (dragFrom.x + dragTo.x) / 2, y: (dragFrom.y + dragTo.y) / 2)
        sendMouse([(.leftMouseDown, dragFrom), (.leftMouseDragged, middle), (.leftMouseDragged, dragTo), (.leftMouseUp, dragTo)], to: pdfView)

        XCTAssertEqual(seeks.count, 1, "A drag must not seek")
        let dragged = pdfView.currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        XCTAssertFalse(dragged.isEmpty, "Drag-selection must still work while Read Aloud is open")
        XCTAssertEqual(session.selection?.text, dragged)
        pdf.ttsSessionActive = false
        try opened.staged.hashGuard.verify()
    }

    /// PDF-02: go-to-action outline entries count, and an entry without a page never names a page.
    @MainActor
    func testPDFOutlineGoToActionAndPagelessEntry() throws {
        let opened = try openCorpusBook(id: "pdf-text-10p", caseName: "tts-pdf-outline")
        defer { opened.close() }
        let session = opened.session
        let pdf = try XCTUnwrap(opened.wc.pdfController)
        let document = try XCTUnwrap(pdf.pdfView.document)

        // Built in memory over a separate copy, so the open book is never modified.
        let copy = try XCTUnwrap(PDFDocument(url: opened.staged.openURL))
        let root = PDFOutline()
        let intro = PDFOutline()
        intro.label = "Intro"
        intro.destination = PDFDestination(page: try XCTUnwrap(copy.page(at: 0)), at: .zero)
        let viaAction = PDFOutline()
        viaAction.label = "Chapter Two"
        viaAction.action = PDFActionGoTo(destination: PDFDestination(page: try XCTUnwrap(copy.page(at: 2)), at: .zero))
        let pageless = PDFOutline()
        pageless.label = "Bibliography"
        [intro, viaAction, pageless].enumerated().forEach { root.insertChild($1, at: $0) }
        copy.outlineRoot = root

        let rows = ReaderSession.outline(of: copy)
        XCTAssertEqual(rows.map(\.title), ["Intro", "Chapter Two", "Bibliography"])
        XCTAssertEqual(rows.map(\.page), [1, 3, nil], "PDFActionGoTo must resolve to its page")

        session.outline = rows
        pdf.pdfView.go(to: try XCTUnwrap(document.page(at: 5)))
        pdf.publishCurrentPosition()
        XCTAssertEqual(session.sectionTitle, "Chapter Two", "A pageless entry must not win the section title")

        let chapters = try buildChapters(pdf)
        XCTAssertTrue(chapters.contains { $0.title == "Chapter Two" })
        XCTAssertFalse(chapters.contains { $0.title == "Bibliography" })
        try opened.staged.hashGuard.verify()
    }

    /// PDF-04, PDF-05, and PDF-08: rotated pages plan, start, and paint; the player inset survives a layout switch.
    @MainActor
    func testPDFRotatedPagesFollowAndInsetSurvivesDisplayModeSwitch() throws {
        let opened = try openCorpusBook(id: "pdf-mixed-rotation", caseName: "tts-pdf-rotation")
        defer { opened.close() }
        let session = opened.session
        let pdf = try XCTUnwrap(opened.wc.pdfController)
        let pdfView = pdf.pdfView
        let document = try XCTUnwrap(pdfView.document)
        XCTAssertEqual((0..<3).compactMap { document.page(at: $0)?.rotation }, [90, 180, 270])

        let chapters = try buildChapters(pdf)
        let pagesWithText = Set(chapters.flatMap(\.segments).compactMap { segment -> Int? in
            guard case .pdf(let page, _) = segment.locator else { return nil }
            return page
        })
        XCTAssertEqual(pagesWithText, [0, 1, 2], "Every rotated page must contribute segments")

        session.setContinuous(false)
        pdf.applyDisplayMode()
        AppTestHarness.drainRunLoop(cycles: 2)
        for index in 0..<document.pageCount {
            let page = try XCTUnwrap(document.page(at: index))
            pdfView.go(to: page)
            pdfView.layoutSubtreeIfNeeded()
            XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) { pdfView.currentPage === page }, "PDFView did not settle on page \(index)")
            let start = pdf.currentTTSViewportStart(in: chapters)
            let chapter = chapters[start.chapterIndex]
            let segment = chapter.segments[start.segmentIndex]
            guard case .pdf(let startPage, _) = segment.locator else { return XCTFail("Expected a PDF locator") }
            XCTAssertEqual(startPage, index, "PDF-04: the viewport start must be on the shown rotated page")

            pdf.applyTTSHighlight(chapter: chapter, segment: segment, wordRangeInSegment: nil, intent: .recenter)
            let highlight = try XCTUnwrap(pdf.ttsOverlay.highlight)
            XCTAssertTrue(highlight.page === page)
            XCTAssertFalse(highlight.sentence.isEmpty, "PDF-05: page \(index) (rotation \(page.rotation)) must paint the sentence")
            let shown = AppTestHarness.waitUntil(timeout: 2) {
                guard let rect = pdf.ttsOverlay.viewRects(highlight.sentence, on: page).first else { return false }
                return pdfView.convert(rect, from: pdf.ttsOverlay).intersects(pdfView.bounds)
            }
            XCTAssertTrue(shown, "PDF-05: the spoken line on rotated page \(index) must be on screen")
        }
        pdf.clearTTSHighlight()
        XCTAssertNil(pdf.ttsOverlay.highlight)

        // The player's height is remembered for follow-text but never applied to PDFKit's
        // scroll view: a non-zero inset there breaks clicks and selection geometry.
        pdf.setTTSBottomInset(TTSEngine.bottomInset)
        XCTAssertTrue(pdf.ttsSessionActive)
        XCTAssertEqual(pdf.ttsBottomInset, TTSEngine.bottomInset)
        XCTAssertEqual(bottomInset(of: pdf), 0)
        let original = session.continuous
        for continuous in [!original, original] {
            session.setContinuous(continuous)
            pdf.applyDisplayMode()
            AppTestHarness.drainRunLoop(cycles: 4)
            XCTAssertEqual(pdf.ttsBottomInset, TTSEngine.bottomInset, "PDF-08: player height lost after continuous=\(continuous)")
            XCTAssertEqual(bottomInset(of: pdf), 0, "PDF-08: scroll inset must stay zero after continuous=\(continuous)")
        }
        pdf.setTTSBottomInset(0)
        XCTAssertFalse(pdf.ttsSessionActive)
        XCTAssertEqual(pdf.ttsBottomInset, 0)
        XCTAssertEqual(bottomInset(of: pdf), 0)
        try opened.staged.hashGuard.verify()
    }

    /// Running headers (book/chapter titles) and bottom page numbers are skipped by Read Aloud
    /// while body text, footnotes, viewport start, and highlight rects stay exact.
    @MainActor
    func testPDFSkipsRunningHeadersAndPageNumbersWhilePreservingFootnoteAndHighlight() throws {
        let caseDir = try AppTestHarness.scratchRoot()
            .appendingPathComponent("cases/tts-pdf-chrome-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: caseDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: caseDir) }
        let fileURL = caseDir.appendingPathComponent("The Hidden Reality.pdf")
        try Self.writeRunningChromePDF(to: fileURL)

        let seq = AppEnvironment.current.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: fileURL)
        defer {
            wc.tts.stop()
            AppTestHarness.closeDocument(doc, windowController: wc)
        }
        XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: fileURL.path))
        let pdf = try XCTUnwrap(wc.pdfController)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { pdf.didFinishOpeningLayout }, "PDF opening layout never finished")

        let chapters = try buildChapters(pdf)
        let segments = chapters.flatMap(\.segments)
        let spoken = segments.map(\.text)

        XCTAssertFalse(spoken.contains { $0.contains("THE HIDDEN REALITY") }, "Book title running header must be skipped: \(spoken)")
        XCTAssertFalse(spoken.contains { $0.contains("THE MULTIVERSE") }, "Chapter running header must be skipped: \(spoken)")
        for number in 260...265 {
            let token = "\(number)"
            XCTAssertFalse(spoken.contains { $0 == token || $0.split(whereSeparator: \.isWhitespace).contains(Substring(token)) },
                           "Bottom page number \(token) must be skipped: \(spoken)")
        }
        XCTAssertTrue(spoken.contains { $0.contains("fictional doppelgangers") }, "Body text must be preserved")
        XCTAssertTrue(spoken.contains { $0.contains("Glayvin") }, "Footnote text must be preserved")
        XCTAssertTrue(spoken.contains { $0.contains("Why would anyone suppose") }, "Next page body text must be preserved")

        // Viewport start on page 0 must begin on the first body sentence, not the running header.
        let start = pdf.currentTTSViewportStart(in: chapters)
        let firstSegment = chapters[start.chapterIndex].segments[start.segmentIndex]
        XCTAssertTrue(firstSegment.text.contains("In that spirit"), "Expected body start, got '\(firstSegment.text)'")

        // Highlighting the first segment must paint on the body line (below the running header).
        pdf.applyTTSHighlight(chapter: chapters[start.chapterIndex], segment: firstSegment, wordRangeInSegment: nil, intent: .recenter)
        let highlight = try XCTUnwrap(pdf.ttsOverlay.highlight)
        XCTAssertFalse(highlight.sentence.isEmpty, "Body segment must paint highlight rects")
        let bodyRect = try XCTUnwrap(highlight.sentence.first)
        XCTAssertLessThan(bodyRect.midY, 560, "Highlight must sit on the body line (y~540), not the top running header (y~595)")
        pdf.clearTTSHighlight()
    }

    // MARK: - EPUB

    /// WEB-06, WEB-04, WEB-03, and WEB-01 on one EPUB, in the order a reader would hit them.
    @MainActor
    func testEPUBChaptersLayoutsAndClickToSeek() throws {
        let opened = try openCorpusBook(id: "epub-v3-nav", caseName: "tts-epub")
        defer { opened.close() }
        let wc = opened.wc, session = opened.session
        let web = try XCTUnwrap(wc.webController)
        let webView = try XCTUnwrap(web.webView)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { web.spineLoaded })

        let chapters = try buildChapters(web)
        XCTAssertEqual(chapters.map(\.title), ["Chapter 1", "Chapter 2", "Chapter 3"], "WEB-06: chapter titles come from the TOC")
        XCTAssertTrue(chapters[1].fullText.contains("granite breakwater"))

        // WEB-04: two-page columns still report a start in the first spine item.
        wc.twoPages(nil)
        try waitForLayout(web, webView, columns: "2")
        let viewport = try XCTUnwrap(try js("window.readerTTSViewportStart()", webView) as? [String: Any])
        XCTAssertEqual((viewport["sectionIndex"] as? NSNumber)?.intValue, 0)
        XCTAssertEqual(try buildChapters(web).count, 3, "Off-page spine items must still be planned")

        // WEB-03: the reload into Continuous scrolls on its own; that is not the reader leaving the voice.
        var manualScrolls = 0
        web.onManualScrollDuringTTS = { manualScrolls += 1 }
        web.setTTSBottomInset(TTSEngine.bottomInset)
        wc.toggleContinuous(nil)
        try waitForLayout(web, webView, columns: "auto")
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) {
            (try? self.js("document.querySelectorAll(\"section[id^='spine-']\").length", webView) as? Int) == 3
        })
        AppTestHarness.waitUntil(timeout: 1.5) { false }
        XCTAssertEqual(manualScrolls, 0, "WEB-03: didFinish's own scroll must not detach follow-text")
        XCTAssertEqual(try js("window.__readerTTSActive", webView) as? Bool, true, "The reloaded page must keep the player inset")

        // WEB-01: a click in chapter 2 with a selection left in chapter 1.
        try assertWebClickSeeks(
            wc: wc, web: web, webView: webView, session: session,
            selectText: "tidal observatory", clickText: "granite", expectedSection: 1
        )
        web.setTTSBottomInset(0)
        try opened.staged.hashGuard.verify()
    }

    // MARK: - Markdown

    /// WEB-05, WEB-09, WEB-02, and WEB-01 on a generated Markdown file.
    @MainActor
    func testMarkdownExtractionLiveReloadAndClickToSeek() throws {
        let caseDir = try AppTestHarness.scratchRoot()
            .appendingPathComponent("cases/tts-markdown-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: caseDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: caseDir) }
        let fileURL = caseDir.appendingPathComponent("harbor-log.md")
        try Self.markdownFixture.write(to: fileURL, atomically: true, encoding: .utf8)

        let seq = AppEnvironment.current.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: fileURL)
        defer { AppTestHarness.closeDocument(doc, windowController: wc) }
        let session = try XCTUnwrap(doc.session)
        XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: fileURL.path))
        let web = try XCTUnwrap(wc.webController)
        let webView = try XCTUnwrap(web.webView)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { web.spineLoaded })

        let sections = try extractSections(webView)
        let all = sections.map(\.text).joined(separator: "\n")
        XCTAssertTrue(all.contains("Folded"), "WEB-05: a collapsed callout reads its <summary>")
        XCTAssertFalse(all.contains("Hidden secret body"), "WEB-05: a collapsed callout's body is skipped")
        XCTAssertTrue(all.contains("let first = 1\nlet second = 2\nlet third = 3"), "WEB-09: <pre> keeps its line breaks")
        XCTAssertTrue(all.contains("wide cell alpha value"))
        let secondIndex = try XCTUnwrap(sections.first { $0.text.contains("Second Watch") }?.index)

        // WEB-09: a point in the code block maps 1:1 onto the planned UTF-16 text.
        let hit = try offsetAt(needle: "second", occurrence: 0, webView)
        let position = try XCTUnwrap(hit["position"] as? [String: Any], "Code block text must resolve a position")
        let codeSection = try XCTUnwrap((position["sectionIndex"] as? NSNumber)?.intValue)
        let offset = try XCTUnwrap((position["offset"] as? NSNumber)?.intValue)
        let codeText = try XCTUnwrap(sections.first { $0.index == codeSection }?.text) as NSString
        let expected = codeText.range(of: "let second").location + 4
        XCTAssertLessThanOrEqual(abs(offset - expected), 1, "Offset \(offset) must point at 'second' (\(expected))")

        // WEB-02: live reload replaces the text the plan was made from; the page must not stay stale.
        let sentinel = "Reloaded sentinel \(UUID().uuidString.prefix(6))"
        try Self.markdownFixture.replacingOccurrences(of: "Morning crews", with: "\(sentinel). Morning crews")
            .write(to: fileURL, atomically: true, encoding: .utf8)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 3) {
            ((try? self.js("document.body.innerText", webView)) as? String)?.contains(sentinel) == true
        }, "Live reload did not land")
        let afterReload = try offsetAt(needle: "Morning", occurrence: 0, webView)
        XCTAssertNotNil(afterReload["position"] as? [String: Any], "WEB-02: offsets must resolve after live reload")

        // WEB-01: the repeated phrase in the second section seeks there, not to its first occurrence.
        web.setTTSBottomInset(TTSEngine.bottomInset)
        try assertWebClickSeeks(
            wc: wc, web: web, webView: webView, session: session,
            selectText: "Morning crews", clickText: "repeated", occurrence: 1, expectedSection: secondIndex
        )
        web.setTTSBottomInset(0)
    }

    // MARK: - Engine and controls

    /// ENG-01: one voice at a time across windows. A late plan for the stopped engine is dropped.
    @MainActor
    func testStartingAnotherEngineStopsTheActiveOne() {
        let first = TTSEngine(), second = TTSEngine()
        let firstBridge = StubBridge(), secondBridge = StubBridge()
        first.bridge = firstBridge
        second.bridge = secondBridge
        var announcers: [ObjectIdentifier] = []
        let token = NotificationCenter.default.addObserver(forName: .readerTTSWillStart, object: nil, queue: nil) { note in
            if let engine = note.object as AnyObject? { announcers.append(ObjectIdentifier(engine)) }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        first.open(from: .viewport)
        XCTAssertTrue(first.isActive, "A building plan keeps the engine active")
        second.open(from: .viewport)
        XCTAssertEqual(announcers, [ObjectIdentifier(first), ObjectIdentifier(second)])
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 1) { !first.isActive }, "ENG-01: the first engine must stop")
        XCTAssertTrue(second.isActive)

        firstBridge.finishBuild(with: [Self.plan()])
        AppTestHarness.drainRunLoop()
        XCTAssertFalse(first.isActive, "A plan that arrives after stop must not reopen the player")
        XCTAssertFalse(first.state.isPresented)
        second.stop()
        XCTAssertFalse(second.isActive)
    }

    /// ENG-04: an empty plan from a page still loading is not "no readable text".
    @MainActor
    func testEmptyPlanWhileLoadingSaysLoading() {
        for (loading, message) in [(true, "Document is still loading"), (false, "No readable text in this document")] {
            let engine = TTSEngine()
            let bridge = StubBridge()
            bridge.isTTSDocumentLoading = loading
            engine.bridge = bridge
            var toasts: [String] = []
            engine.onToast = { toasts.append($0) }
            engine.open(from: .viewport)
            bridge.finishBuild(with: [])
            XCTAssertEqual(toasts, [message], "loading=\(loading)")
            XCTAssertFalse(engine.isActive)
            XCTAssertFalse(engine.state.isPresented)
        }
    }

    /// ENG-07: hiding the player mid-drag lets the scrubber follow playback again.
    @MainActor
    func testHidingPlayerResetsScrubberDrag() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let pane = NSView(frame: window.contentLayoutRect)
        window.contentView = pane
        let host = TTSPlayerHost(pane: pane)
        host.setVisible(true)
        host.view.layoutSubtreeIfNeeded()
        let scrubber = try XCTUnwrap(descendants(of: host.view).first { $0.accessibilityRole() == .slider } as? NSControl)
        func shownElapsed() -> String? { scrubber.accessibilityValue() as? String }

        host.view.render(TTSEngineState(isPresented: true, elapsed: 10, duration: 100))
        XCTAssertEqual(shownElapsed(), TTSTimeEstimator.formatElapsed(10))

        let left = scrubber.convert(NSPoint(x: 0, y: scrubber.bounds.midY), to: nil)
        scrubber.mouseDown(with: try mouseEvent(.leftMouseDown, at: left, in: window))
        host.view.render(TTSEngineState(isPresented: true, elapsed: 50, duration: 100))
        XCTAssertEqual(shownElapsed(), TTSTimeEstimator.formatElapsed(0), "A drag holds the track still")

        // The mouse up never arrives: the player closed under the pointer.
        host.setVisible(false)
        host.view.render(TTSEngineState(isPresented: true, elapsed: 25, duration: 100))
        XCTAssertEqual(shownElapsed(), TTSTimeEstimator.formatElapsed(25), "ENG-07: the scrubber must not stay frozen")
    }
}

// MARK: - Helpers

private struct OpenedBook {
    let staged: StagedBook
    let doc: ReaderDocument
    let wc: ReaderWindowController
    let session: ReaderSession

    @MainActor func close() {
        wc.tts.stop()
        AppTestHarness.closeDocument(doc, windowController: wc)
        staged.cleanup()
    }
}

/// A document that answers only when told to, so engine tests never reach audio.
@MainActor
private final class StubBridge: TTSDocumentBridge {
    var isTTSDocumentLoading = false
    var onManualScrollDuringTTS: (() -> Void)?
    var preferredTTSAppearanceIsDark: Bool { false }
    private var pendingBuild: (([TTSChapterPlan]) -> Void)?

    func buildTTSChapters(completion: @escaping ([TTSChapterPlan]) -> Void) { pendingBuild = completion }

    func finishBuild(with plans: [TTSChapterPlan]) {
        let completion = pendingBuild
        pendingBuild = nil
        completion?(plans)
    }

    func currentTTSViewportStart(in chapters: [TTSChapterPlan]) -> (chapterIndex: Int, segmentIndex: Int, utf16Offset: Int) { (0, 0, 0) }
    func applyTTSHighlight(chapter: TTSChapterPlan, segment: TTSDocumentSegment, wordRangeInSegment: NSRange?, intent: TTSScrollIntent) {}
    func clearTTSHighlight() {}
    func clearTTSSelection() {}
    func selectText(at locator: TTSSegmentLocator, completion: @escaping (Bool) -> Void) { completion(false) }
    func scrollToActiveTTSHighlight(animated: Bool) {}
    func setTTSBottomInset(_ inset: CGFloat) {}
}

private extension TTSIntegrationTests {
    static let markdownFixture = """
    # Harbor Log

    The repeated phrase rides the tide. Morning crews count the buoys.

    > [!note]- Folded
    > Hidden secret body

    ```swift
    let first = 1
    let second = 2
    let third = 3
    ```

    | Column A | Column B | Column C | Column D | Column E | Column F | Column G |
    | --- | --- | --- | --- | --- | --- | --- |
    | wide cell alpha value | wide cell beta value | gamma value | delta value | epsilon value | zeta value | eta value |

    ## Second Watch

    The repeated phrase rides the tide. Evening crews stow the lines.

    """

    static func writeRunningChromePDF(to url: URL) throws {
        let data = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 420, height: 630)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw NSError(domain: "TTSIntegrationTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create PDF context"])
        }
        let headerAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9)]
        let bodyAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11)]
        let bodies = [
            "In that spirit, then, consider the fictional doppelgangers in the cosmos.",
            "Why would anyone suppose that reality repeats across infinite space?",
            "Yet the quilted multiverse rests on a straightforward geometric premise.",
            "Every finite patch of matter can be arranged in only finitely many ways.",
            "Beyond our cosmic horizon, those arrangements must eventually recur.",
            "Closing thought on parallel domains brings this chapter to a rest.",
        ]
        for (index, body) in bodies.enumerated() {
            ctx.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            let header = index % 2 == 0 ? "THE HIDDEN REALITY" : "THE MULTIVERSE"
            NSAttributedString(string: header, attributes: headerAttrs).draw(at: NSPoint(x: 155, y: 590))
            NSAttributedString(string: body, attributes: bodyAttrs).draw(at: NSPoint(x: 48, y: 540))
            if index == 0 {
                NSAttributedString(
                    string: "*'Glayvin' is a term of indeterminate meaning, coined by The Simpsons.",
                    attributes: headerAttrs
                ).draw(at: NSPoint(x: 48, y: 82))
            }
            NSAttributedString(string: "\(260 + index)", attributes: headerAttrs).draw(at: NSPoint(x: 204, y: 36))
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
        }
        ctx.closePDF()
        try (data as Data).write(to: url, options: .atomic)
    }

    static func plan() -> TTSChapterPlan {
        let text = "One short sentence."
        let segment = TTSDocumentSegment(
            sentenceIndex: 0, text: text, wordRanges: [TTSUTF16Range(location: 0, length: 3)],
            locator: .web(sectionIndex: 0, textOffset: 0, textLength: text.utf16.count)
        )
        return TTSChapterPlan(chapterIndex: 0, title: "Stub", totalChapters: 1, segments: [segment])
    }

    @MainActor
    func openCorpusBook(id: String, caseName: String) throws -> OpenedBook {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.book(id: id), "Corpus book \(id) is missing")
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: caseName)
        let seq = AppEnvironment.current.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL)
        let session = try XCTUnwrap(doc.session)
        XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: staged.bookFileURL.path))
        // First draw can come before viewDidAppear's deferred fit + restorePositionOnce. If a test
        // navigates in between, that restore scrolls the page away again ("Word must be on screen").
        if let pdf = wc.pdfController {
            XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { pdf.didFinishOpeningLayout }, "PDF opening layout never finished")
        }
        return OpenedBook(staged: staged, doc: doc, wc: wc, session: session)
    }

    @MainActor
    func buildChapters(_ bridge: TTSDocumentBridge) throws -> [TTSChapterPlan] {
        var plans: [TTSChapterPlan]?
        bridge.buildTTSChapters { plans = $0 }
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { plans != nil }, "buildTTSChapters never completed")
        let result = try XCTUnwrap(plans)
        XCTAssertFalse(result.isEmpty)
        return result
    }

    // MARK: PDF geometry and events

    func wordRanges(in text: String) -> [NSRange] {
        let regex = try? NSRegularExpression(pattern: "[A-Za-z]{3,}")
        return regex?.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)).map(\.range) ?? []
    }

    func viewCenter(of range: NSRange, on page: PDFPage, in pdfView: PDFView) throws -> NSPoint {
        let selection = try XCTUnwrap(page.selection(for: range))
        let rect = pdfView.convert(selection.bounds(for: page), from: page)
        XCTAssertTrue(pdfView.bounds.contains(NSPoint(x: rect.midX, y: rect.midY)), "Word must be on screen")
        return NSPoint(x: rect.midX, y: rect.midY)
    }

    func mouseEvent(_ type: NSEvent.EventType, at windowPoint: NSPoint, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(
            with: type, location: windowPoint, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
        ))
    }

    /// Delivers real mouse events to the view, the way the window would.
    @MainActor
    func sendMouse(_ steps: [(NSEvent.EventType, NSPoint)], to view: NSView) {
        guard let window = view.window else { return XCTFail("View has no window") }
        var events: [NSEvent] = []
        for (type, point) in steps {
            guard let event = try? mouseEvent(type, at: view.convert(point, to: nil), in: window) else { return XCTFail("No event") }
            events.append(event)
        }
        guard let first = events.first else { return }
        // PDFView.mouseDown may enter a modal tracking loop; enqueue follow-ups first.
        for follow in events.dropFirst() {
            NSApp.postEvent(follow, atStart: false)
        }
        window.makeKeyAndOrderFront(nil)
        let hit = window.contentView?.hitTest(first.locationInWindow) ?? view
        hit.mouseDown(with: first)
        while let pending = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: Date(timeIntervalSinceNow: 0.05), inMode: .default, dequeue: true) {
            window.sendEvent(pending)
        }
        AppTestHarness.drainRunLoop()
    }

    func bottomInset(of pdf: PDFContainerViewController) -> CGFloat? {
        pdf.enclosingScrollClip(in: pdf.pdfView)?.enclosingScrollView?.contentInsets.bottom
    }

    func descendants(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap(descendants(of:))
    }

    // MARK: Web page

    func js(_ script: String, _ webView: WKWebView) throws -> Any? {
        try AppTestHarness.evaluateJS(script, in: webView)
    }

    func jsString(_ value: String) -> String {
        String(decoding: (try? JSONEncoder().encode(value)) ?? Data("\"\"".utf8), as: UTF8.self)
    }

    @MainActor
    func waitForLayout(_ web: WebDocumentContainerViewController, _ webView: WKWebView, columns: String) throws {
        let ready = AppTestHarness.waitUntil(timeout: 10) {
            guard web.spineLoaded else { return false }
            return (try? self.js("getComputedStyle(document.body).columnCount", webView) as? String) == columns
        }
        XCTAssertTrue(ready, "Page did not reload into column-count \(columns)")
        AppTestHarness.drainRunLoop(cycles: 4)
    }

    func extractSections(_ webView: WKWebView) throws -> [(index: Int, text: String)] {
        let rows = try XCTUnwrap(try js("window.readerTTSExtractSections([])", webView) as? [[String: Any]])
        return rows.compactMap { row in
            guard let index = (row["index"] as? NSNumber)?.intValue, let text = row["text"] as? String else { return nil }
            return (index, text)
        }
    }

    /// Scrolls the `occurrence`th text node holding `needle` into view and returns the CSS point of its first letter.
    func pointOf(needle: String, occurrence: Int, _ webView: WKWebView) throws -> (x: Double, y: Double) {
        let script = """
        (function (needle, wanted) {
          const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
          let node, seen = 0;
          while ((node = walker.nextNode())) {
            const at = node.nodeValue.indexOf(needle);
            if (at < 0 || seen++ !== wanted) continue;
            node.parentElement.scrollIntoView({ block: "center" });
            const range = document.createRange();
            range.setStart(node, at + 1);
            range.setEnd(node, at + 2);
            const box = range.getClientRects()[0];
            return [box.left + box.width / 2, box.top + box.height / 2];
          }
          return null;
        })(\(jsString(needle)), \(occurrence))
        """
        let pair = try XCTUnwrap(try js(script, webView) as? [NSNumber], "No text node holds '\(needle)'")
        return (pair[0].doubleValue, pair[1].doubleValue)
    }

    func offsetAt(needle: String, occurrence: Int, _ webView: WKWebView) throws -> [String: Any] {
        let point = try pointOf(needle: needle, occurrence: occurrence, webView)
        return try XCTUnwrap(try js("window.readerTTSOffsetAt(\(point.x), \(point.y))", webView) as? [String: Any])
    }

    /// WEB-01: with a selection elsewhere, a plain click collapses it and seeks through Swift.
    @MainActor
    func assertWebClickSeeks(
        wc: ReaderWindowController, web: WebDocumentContainerViewController, webView: WKWebView, session: ReaderSession,
        selectText: String, clickText: String, occurrence: Int = 0, expectedSection: Int,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let selectScript = """
        (function (needle) {
          const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
          let node;
          while ((node = walker.nextNode())) {
            const at = node.nodeValue.indexOf(needle);
            if (at < 0) continue;
            const range = document.createRange();
            range.setStart(node, at);
            range.setEnd(node, at + needle.length);
            getSelection().removeAllRanges();
            getSelection().addRange(range);
            return getSelection().toString();
          }
          return null;
        })(\(jsString(selectText)))
        """
        XCTAssertEqual(try js(selectScript, webView) as? String, selectText, file: file, line: line)
        session.selection = SelectionContext(
            text: selectText, page: nil, cfi: nil, section: nil, prefix: "", suffix: "", sentence: selectText, rects: [], ttsStart: nil
        )
        wc.ttsStartKey = nil

        let point = try pointOf(needle: clickText, occurrence: occurrence, webView)
        let clickScript = """
        (function (x, y) {
          const target = document.elementFromPoint(x, y);
          const base = { clientX: x, clientY: y, button: 0, detail: 1, bubbles: true, cancelable: true, view: window };
          target.dispatchEvent(new MouseEvent("mousedown", Object.assign({ buttons: 1 }, base)));
          target.dispatchEvent(new MouseEvent("mouseup", Object.assign({ buttons: 0 }, base)));
          target.dispatchEvent(new MouseEvent("click", Object.assign({ buttons: 0 }, base)));
          return getSelection().isCollapsed;
        })(\(point.x), \(point.y))
        """
        XCTAssertEqual(try js(clickScript, webView) as? Bool, true, "The click must collapse the selection", file: file, line: line)
        let arrived = AppTestHarness.waitUntil(timeout: 5) { wc.ttsStartKey != nil }
        wc.tts.stop()
        XCTAssertTrue(arrived, "tts-click-seek never reached startReading", file: file, line: line)
        AppTestHarness.drainRunLoop(cycles: 3)
        XCTAssertNil(session.selection, "A seek must drop the old selection", file: file, line: line)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 1) { !wc.helpCard.isShowing }, "Help must not be offered for a seek", file: file, line: line)
        let key = try XCTUnwrap(wc.ttsStartKey, file: file, line: line)
        XCTAssertTrue(key.pane == ObjectIdentifier(web), file: file, line: line)
        XCTAssertEqual(key.position?.pageOrSection, expectedSection, "Seek must land in the clicked section", file: file, line: line)
        XCTAssertTrue(key.text.contains(clickText), "Seek word '\(key.text)' should be '\(clickText)'", file: file, line: line)
        XCTAssertEqual(try js("getSelection().isCollapsed", webView) as? Bool, true, file: file, line: line)
    }
}

// MARK: - Audiobook Sync & Menus

extension TTSIntegrationTests {
    @MainActor
    func testAudiobookDiscoverySyncMenuAndFallbackToggle() throws {
        let opened = try openCorpusBook(id: "pdf-text-10p", caseName: "tts-audiobook")
        defer { opened.close() }
        let wc = opened.wc

        // 1. Without a sibling audiobook, Voice menu shows disabled Audiobook entry.
        wc.tts.open(from: .viewport)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 3) { wc.tts.state.isPresented })
        XCTAssertFalse(wc.tts.state.isAudiobookAvailable)
        XCTAssertFalse(wc.tts.state.isUsingAudiobook)
        let menuWithout = wc.ttsPlayer.view.makeSpeedMenu()
        let voiceSubWithout = try XCTUnwrap(menuWithout.item(withTitle: "Voice")?.submenu)
        let unavailableItem = voiceSubWithout.items.first { $0.title.contains("Audiobook") && !$0.isSectionHeader }
        XCTAssertNotNil(unavailableItem)
        XCTAssertFalse(unavailableItem?.isEnabled ?? true)
        wc.tts.stop()

        // 2. Stage a valid 2-second M4A audiobook + matching .sync.json next to the open PDF.
        let bookDir = opened.staged.openURL.deletingLastPathComponent()
        let audioDir = bookDir.appendingPathComponent("audio", isDirectory: true)
        try FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)
        let audioURL = audioDir.appendingPathComponent("book.m4a")
        try writeSilentM4A(to: audioURL, durationSec: 2.0)

        let pageText = wc.pdfController?.pdfView.document?.page(at: 0)?.string ?? "Page one text"
        let words = pageText.split(whereSeparator: \.isWhitespace).prefix(12).enumerated().map { idx, tok in
            AudiobookTimedWord(
                word: String(tok),
                startSec: Double(idx) * 0.15,
                endSec: Double(idx) * 0.15 + 0.12,
                confidence: 0.97
            )
        }
        let syncMap = AudiobookSyncMap(
            audioFile: audioURL.lastPathComponent,
            audioDurationSec: 2.0,
            aligner: "ctc-forced-aligner",
            words: words
        )
        try syncMap.save(to: audioDir.appendingPathComponent("book.sync.json").path)
        try """
        ---
        type: audiobook
        title: "Corpus Test Book"
        narrator: "Test Narrator"
        ---
        """.write(to: bookDir.appendingPathComponent("audiobook.md"), atomically: true, encoding: .utf8)

        // 3. Opening Read Aloud now auto-selects Audiobook mode and exposes checked Voice menu item.
        wc.tts.open(from: .viewport)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 3) { wc.tts.state.isPresented && wc.tts.state.isUsingAudiobook })
        XCTAssertTrue(wc.tts.state.isAudiobookAvailable)
        XCTAssertEqual(wc.tts.state.audiobookLabel, "Audiobook — Test Narrator")

        let menuWith = wc.ttsPlayer.view.makeSpeedMenu()
        let voiceSubWith = try XCTUnwrap(menuWith.item(withTitle: "Voice")?.submenu)
        let audiobookItem = try XCTUnwrap(voiceSubWith.items.first {
            ($0.representedObject as? String) == AudiobookVoiceSelection.identifier
        })
        XCTAssertTrue(audiobookItem.isEnabled)
        XCTAssertEqual(audiobookItem.state, .on)
        XCTAssertEqual(audiobookItem.title, "Audiobook — Test Narrator")

        // Pacing must stay silent even when an audiobook is preferred.
        wc.tts.setMode(.pacer)
        XCTAssertFalse(wc.tts.state.isUsingAudiobook)
        wc.tts.setPreferAudiobook(true)
        XCTAssertFalse(wc.tts.state.isUsingAudiobook)
        wc.tts.setMode(.audio)
        XCTAssertTrue(wc.tts.state.isUsingAudiobook)

        // 4. Switching to a Kokoro voice leaves Audiobook mode; selecting Audiobook switches back.
        wc.tts.setVoiceIdentifier(KokoroVoiceCatalog.defaultVoiceID)
        XCTAssertFalse(wc.tts.state.isUsingAudiobook)
        wc.tts.setVoiceIdentifier(AudiobookVoiceSelection.identifier)
        XCTAssertTrue(wc.tts.state.isUsingAudiobook)

        // 5. Tools menu toggle updates preference and live state.
        let toggleMenuItem = NSMenuItem(
            title: "Use Audiobook When Available",
            action: #selector(ReaderWindowController.togglePreferAudiobook(_:)),
            keyEquivalent: ""
        )
        XCTAssertTrue(wc.validateMenuItem(toggleMenuItem))
        XCTAssertEqual(toggleMenuItem.state, .on)
        wc.togglePreferAudiobook(nil)
        XCTAssertFalse(wc.tts.state.isUsingAudiobook)
        XCTAssertTrue(wc.validateMenuItem(toggleMenuItem))
        XCTAssertEqual(toggleMenuItem.state, .off)

        wc.tts.stop()
        try opened.staged.hashGuard.verify()
    }

    @MainActor
    func testUnplayableAudiobookFallsBackAutomaticallyToTTS() throws {
        let opened = try openCorpusBook(id: "pdf-text-10p", caseName: "tts-audiobook-corrupt")
        defer { opened.close() }
        let wc = opened.wc

        let bookDir = opened.staged.openURL.deletingLastPathComponent()
        let audioDir = bookDir.appendingPathComponent("audio", isDirectory: true)
        try FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)
        // Simulate an empty/unsynced/corrupt M4B placeholder file.
        try Data("not-valid-audio".utf8).write(to: audioDir.appendingPathComponent("broken.m4b"))

        wc.tts.open(from: .viewport)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) {
            wc.tts.state.isPresented && !wc.tts.state.isUsingAudiobook
        }, "Unplayable audiobook must fall back automatically to synthesized TTS")
        XCTAssertTrue(wc.tts.state.isAudiobookAvailable)

        // Changing speed externally after an unplayable fallback must not re-try the broken audiobook.
        var saved = AppEnvironment.current.settings.load()
        saved.ttsRateMultiplier = 1.25
        AppEnvironment.current.settings.save(saved)
        NotificationCenter.default.post(name: .ttsSettingsDidChange, object: nil)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 1.5) { abs(wc.tts.state.rate - 1.25) < 0.01 })
        XCTAssertFalse(wc.tts.state.isUsingAudiobook)

        wc.tts.stop()
        try opened.staged.hashGuard.verify()
    }

    @MainActor
    func testAudiobookSkipScrubWhilePausedAndFinishAtEndAndVoiceSwitch() throws {
        let opened = try openCorpusBook(id: "pdf-text-10p", caseName: "tts-audiobook-seek-end")
        defer { opened.close() }
        let wc = opened.wc

        let bookDir = opened.staged.openURL.deletingLastPathComponent()
        let audioDir = bookDir.appendingPathComponent("audio", isDirectory: true)
        try FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)
        let audioURL = audioDir.appendingPathComponent("book.m4a")
        try writeSilentM4A(to: audioURL, durationSec: 20.0)

        let pageText = wc.pdfController?.pdfView.document?.page(at: 0)?.string ?? "Page one text"
        let words = pageText.split(whereSeparator: \.isWhitespace).prefix(20).enumerated().map { idx, tok in
            AudiobookTimedWord(
                word: String(tok),
                startSec: Double(idx) * 0.9,
                endSec: Double(idx) * 0.9 + 0.8,
                confidence: 0.98
            )
        }
        let syncMap = AudiobookSyncMap(
            audioFile: audioURL.lastPathComponent,
            audioDurationSec: 20.0,
            aligner: "ctc-forced-aligner",
            words: words
        )
        try syncMap.save(to: audioDir.appendingPathComponent("book.sync.json").path)

        wc.tts.open(from: .viewport)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) {
            wc.tts.state.isPresented && wc.tts.state.isUsingAudiobook && wc.tts.state.statusDetail == nil
        })

        // 1. Pause, then scrub to 60% while paused: elapsed must update immediately without lagging.
        wc.tts.pause()
        XCTAssertEqual(wc.tts.state.status, .paused)
        let chapterDur = wc.tts.state.duration
        XCTAssertGreaterThan(chapterDur, 5.0)
        wc.tts.seek(toFraction: 0.6, chapterIndex: wc.tts.chapterIndex)
        XCTAssertEqual(wc.tts.state.elapsed, chapterDur * 0.6, accuracy: 0.25, "Scrubbing while paused must immediately update elapsed")
        XCTAssertTrue(wc.tts.state.autoScrollEnabled)

        // 2. Skip past end -> finishAtEnd must keep elapsed == duration (not Kokoro's text estimate).
        wc.tts.skip(bySeconds: 30)
        XCTAssertTrue(wc.tts.reachedEnd)
        XCTAssertEqual(wc.tts.state.status, .paused)
        XCTAssertEqual(wc.tts.state.elapsed, wc.tts.state.duration, accuracy: 0.2)

        // 3. Skip back from reachedEnd -> clears reachedEnd and resumes from the rewound time.
        wc.tts.skip(bySeconds: -5)
        XCTAssertFalse(wc.tts.reachedEnd, "Skipping backward from end must clear reachedEnd")
        XCTAssertGreaterThan(wc.tts.state.elapsed, 1.0)
        let rewoundElapsed = wc.tts.state.elapsed
        wc.tts.resume()
        XCTAssertEqual(wc.tts.state.status, .playing)
        XCTAssertGreaterThanOrEqual(wc.tts.state.elapsed, rewoundElapsed - 0.5)

        // 4. Picking a Kokoro voice updates preference so external settings changes do not hijack back to Audiobook.
        wc.tts.setVoiceIdentifier(KokoroVoiceCatalog.defaultVoiceID)
        XCTAssertFalse(wc.tts.state.isUsingAudiobook)
        XCTAssertFalse(AppEnvironment.current.settings.load().ttsPreferAudiobook)
        var saved = AppEnvironment.current.settings.load()
        saved.ttsRateMultiplier = 1.5
        AppEnvironment.current.settings.save(saved)
        NotificationCenter.default.post(name: .ttsSettingsDidChange, object: nil)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 1.5) { abs(wc.tts.state.rate - 1.5) < 0.01 })
        XCTAssertFalse(wc.tts.state.isUsingAudiobook, "External speed change must not bounce Kokoro back into Audiobook mode")

        wc.tts.stop()
        try opened.staged.hashGuard.verify()
    }

    @MainActor
    func testAudiobookPauseWhilePreparingStaysPaused() throws {
        let opened = try openCorpusBook(id: "pdf-text-10p", caseName: "tts-audiobook-pause-prep")
        defer { opened.close() }
        let wc = opened.wc

        let bookDir = opened.staged.openURL.deletingLastPathComponent()
        let audioDir = bookDir.appendingPathComponent("audio", isDirectory: true)
        try FileManager.default.createDirectory(at: audioDir, withIntermediateDirectories: true)
        try writeSilentM4A(to: audioDir.appendingPathComponent("book.m4a"), durationSec: 5.0)

        wc.tts.open(from: .viewport)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 3) { wc.tts.state.isPresented && wc.tts.state.isUsingAudiobook })
        wc.tts.pause()
        XCTAssertEqual(wc.tts.state.status, .paused)

        // Wait for async prepare to finish; playback must stay paused, never start playing aloud.
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { wc.tts.state.statusDetail == nil })
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        XCTAssertEqual(wc.tts.state.status, .paused)
        XCTAssertEqual(wc.tts.state.elapsed, 0, accuracy: 0.25)

        wc.tts.stop()
        try opened.staged.hashGuard.verify()
    }

    private func writeSilentM4A(to url: URL, durationSec: Double) throws {
        let sampleRate = 16_000.0
        let frameCount = AVAudioFrameCount(sampleRate * durationSec)
        guard let pcmFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: frameCount) else {
            throw NSError(domain: "AudiobookTest", code: 1)
        }
        buffer.frameLength = frameCount
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
    }
}
