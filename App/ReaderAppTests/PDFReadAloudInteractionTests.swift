import AppKit
import Foundation
import PDFKit
import ReaderCore
import ReaderTestSupport
import XCTest
@testable import Reader

/// Clicking, selecting, and navigating a PDF while the Read Aloud player is open.
/// The player covers `TTSEngine.bottomInset` points of the pane; none of that may leak
/// into PDFKit's own geometry.
@MainActor
final class PDFReadAloudInteractionTests: XCTestCase {
    private var staged: StagedBook?
    private var document: ReaderDocument?
    private var windowController: ReaderWindowController?

    override func setUpWithError() throws {
        try super.setUpWithError()
        AppTestHarness.closeAllOpenDocuments()
        AppTestHarness.resetIsolatedAppState()
    }

    override func tearDownWithError() throws {
        windowController?.tts.stop()
        AppTestHarness.closeAllOpenDocuments()
        try staged?.hashGuard.verify()
        staged?.cleanup()
        staged = nil
        document = nil
        windowController = nil
        AppTestHarness.resetIsolatedAppState()
        try super.tearDownWithError()
    }

    // MARK: - BUG-1: the player's inset never reaches PDFKit

    func testPlayerInsetLeavesPDFScrollViewInsetsAtZero() throws {
        let pdf = try openTenPagePDF(caseName: "pdf-tts-insets")
        let clip = try XCTUnwrap(pdf.enclosingScrollClip(in: pdf.pdfView))
        let scroll = try XCTUnwrap(clip.enclosingScrollView)

        pdf.setTTSBottomInset(TTSEngine.bottomInset)
        XCTAssertEqual(scroll.contentInsets.bottom, 0, "The player's height must not become a PDFKit content inset")
        pdf.view.needsLayout = true
        pdf.view.layoutSubtreeIfNeeded()
        AppTestHarness.drainRunLoop()

        XCTAssertTrue(pdf.ttsSessionActive)
        XCTAssertEqual(pdf.ttsBottomInset, TTSEngine.bottomInset)
        XCTAssertEqual(scroll.contentInsets.bottom, 0)
        XCTAssertEqual(scroll.contentInsets.top, 0)
        XCTAssertEqual(clip.contentInsets.bottom, 0)

        // The follow planner still knows about the pill, but scrolls only within the real range.
        let axis = pdf.scrollAxis(of: clip)
        XCTAssertEqual(axis.bottomInset, Double(TTSEngine.bottomInset))
        let documentFrame = try XCTUnwrap(clip.documentView).frame
        XCTAssertGreaterThanOrEqual(axis.minOriginY, Double(documentFrame.minY) - 0.5)
        XCTAssertLessThanOrEqual(axis.maxOriginY, Double(documentFrame.maxY - clip.bounds.height) + 0.5)

        // A stray inset (from AppKit or an older build) is cleared the next time the player resizes.
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 136, right: 0)
        pdf.setTTSBottomInset(TTSEngine.bottomInset)
        XCTAssertEqual(scroll.contentInsets.bottom, 0)

        pdf.setTTSBottomInset(0)
        XCTAssertFalse(pdf.ttsSessionActive)
        XCTAssertEqual(pdf.ttsBottomInset, 0)
        XCTAssertEqual(scroll.contentInsets.bottom, 0)
    }

    /// The screen-recording bug: one click selected about six lines and scrolled the page by the inset.
    func testClickToSeekHitsTheClickedWordAndDoesNotScrollOrSelect() throws {
        let pdf = try openTenPagePDF(caseName: "pdf-tts-click")
        pdf.setTTSBottomInset(TTSEngine.bottomInset)
        let target = try revealWord("brown", onPage: 3, in: pdf)
        let clip = try XCTUnwrap(pdf.enclosingScrollClip(in: pdf.pdfView))
        let originBefore = clip.bounds.origin.y
        let point = NSPoint(x: target.viewRect.midX, y: target.viewRect.midY)

        var seeks: [(point: NSPoint, word: NSRect, originY: CGFloat, selected: String)] = []
        let realSeek = pdf.pdfView.onTTSClickSeek
        pdf.pdfView.onTTSClickSeek = { seekPoint in
            let selected = pdf.pdfView.currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            // Where the word is when the seek fires, so layout settling after the reveal cannot skew it.
            let word = pdf.pdfView.convert(target.pageRect, from: target.page)
            seeks.append((seekPoint, word, clip.bounds.origin.y, selected))
            realSeek?(seekPoint)
        }

        try sendMouse([(.leftMouseDown, point), (.leftMouseUp, point)], to: pdf.pdfView)

        let seek = try XCTUnwrap(seeks.first, "A click while listening must seek")
        XCTAssertEqual(seeks.count, 1)
        XCTAssertTrue(seek.word.insetBy(dx: -2, dy: -2).contains(seek.point), "The seek must land on the clicked word: \(seek.point) vs \(seek.word)")
        XCTAssertEqual(seek.originY, originBefore, accuracy: 0.5, "A click must not scroll the page (+\(seek.originY - originBefore)pt)")
        XCTAssertEqual(seek.selected, "", "A zero-drag click must not select text; got \(seek.selected.count) characters")
        XCTAssertNil(doc().session?.selection)

        let key = try XCTUnwrap(windowController?.ttsStartKey, "The seek must reach startReading")
        XCTAssertEqual(key.position?.pageOrSection, 2)
        let text = try XCTUnwrap(target.page.string) as NSString
        XCTAssertEqual(key.position?.utf16Offset, text.range(of: "brown").location, "Seek must start at the clicked word, not a line \(TTSEngine.bottomInset)pt away")
    }

    func testDoubleClickSelectsTheWordUnderThePointerAndBarSitsOnIt() throws {
        let pdf = try openTenPagePDF(caseName: "pdf-tts-select")
        pdf.setTTSBottomInset(TTSEngine.bottomInset)
        // Seeking would start the voice; this test is about selection geometry only.
        pdf.pdfView.onTTSClickSeek = { _ in }
        let target = try revealWord("brown", onPage: 3, in: pdf)
        let clip = try XCTUnwrap(pdf.enclosingScrollClip(in: pdf.pdfView))
        let originBefore = clip.bounds.origin.y
        let point = NSPoint(x: target.viewRect.midX, y: target.viewRect.midY)

        try sendMouse([(.leftMouseDown, point), (.leftMouseUp, point)], to: pdf.pdfView, clickCount: 1)
        try sendMouse([(.leftMouseDown, point), (.leftMouseUp, point)], to: pdf.pdfView, clickCount: 2)

        let selection = try XCTUnwrap(pdf.pdfView.currentSelection, "Double-click should select a word")
        XCTAssertEqual(selection.string?.trimmingCharacters(in: .whitespacesAndNewlines), "brown")
        XCTAssertEqual(selection.selectionsByLine().count, 1)
        let page = try XCTUnwrap(selection.pages.first)
        XCTAssertEqual(page, target.page)
        // The selection sits on the clicked text, not one player-height away from it.
        let viewBounds = pdf.pdfView.convert(selection.bounds(for: page), from: page)
        XCTAssertEqual(viewBounds.midY, target.viewRect.midY, accuracy: 2)
        XCTAssertEqual(viewBounds.midX, target.viewRect.midX, accuracy: 2)
        XCTAssertEqual(clip.bounds.origin.y, originBefore, accuracy: 0.5)

        // The rects stored for a highlight are the word's own page rects.
        let context = try XCTUnwrap(doc().session?.selection)
        XCTAssertEqual(context.text, "brown")
        XCTAssertEqual(context.page, 3)
        let rect = try XCTUnwrap(context.rects.first)
        XCTAssertEqual(rect[1], Double(target.pageRect.minY), accuracy: 2)
        XCTAssertEqual(rect[3], Double(target.pageRect.maxY), accuracy: 2)

        try assertSelectionBarHugs(viewBounds, in: pdf)
    }

    func testDragSelectsTheDraggedTextAndBarSitsOnItDuringReadAloud() throws {
        let pdf = try openTenPagePDF(caseName: "pdf-tts-drag")
        pdf.setTTSBottomInset(TTSEngine.bottomInset)
        var seeks = 0
        pdf.pdfView.onTTSClickSeek = { _ in seeks += 1 }
        let from = try revealWord("quick", onPage: 3, in: pdf)
        let page = from.page
        let text = try XCTUnwrap(page.string) as NSString
        let toRange = text.range(of: "jumps")
        let toRect = pdf.pdfView.convert(try XCTUnwrap(page.selection(for: toRange)).bounds(for: page), from: page)
        let clip = try XCTUnwrap(pdf.enclosingScrollClip(in: pdf.pdfView))
        let originBefore = clip.bounds.origin.y

        let start = NSPoint(x: from.viewRect.minX + 1, y: from.viewRect.midY)
        let end = NSPoint(x: toRect.maxX - 1, y: toRect.midY)
        let middle = NSPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        try sendMouse([(.leftMouseDown, start), (.leftMouseDragged, middle), (.leftMouseDragged, end), (.leftMouseUp, end)], to: pdf.pdfView)

        XCTAssertEqual(seeks, 0, "A drag must not seek")
        let selection = try XCTUnwrap(pdf.pdfView.currentSelection)
        let selected = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        XCTAssertTrue(selected.hasPrefix("quick") && selected.hasSuffix("jumps"), "Drag must select exactly the dragged words, got \"\(selected)\"")
        XCTAssertEqual(selection.selectionsByLine().count, 1, "A drag along one line must not select several lines")
        XCTAssertEqual(doc().session?.selection?.text, selection.string)
        XCTAssertEqual(clip.bounds.origin.y, originBefore, accuracy: 0.5, "A drag must not scroll the page")

        let viewBounds = pdf.pdfView.convert(selection.bounds(for: page), from: page)
        XCTAssertEqual(viewBounds.midY, from.viewRect.midY, accuracy: 2)
        try assertSelectionBarHugs(viewBounds, in: pdf)
    }

    // MARK: - BUG-2: the reader's navigation detaches follow-text

    func testUserNavigationDuringReadAloudCancelsFollowGlideAndDetaches() throws {
        let pdf = try openTenPagePDF(caseName: "pdf-tts-navigate")
        pdf.setTTSBottomInset(TTSEngine.bottomInset)
        var detached = 0
        pdf.onManualScrollDuringTTS = { detached += 1 }

        func expectDetach(_ label: String, _ action: () -> Void) {
            let timer = armFollowGlide(pdf)
            let before = detached
            action()
            XCTAssertFalse(timer.isValid, "\(label): the follow glide must stop")
            XCTAssertNil(pdf.ttsScrollTimer, label)
            XCTAssertFalse(pdf.ttsScrollSpring.isActive, label)
            XCTAssertEqual(pdf.ttsProgrammaticUntil, .distantPast, label)
            XCTAssertGreaterThan(detached, before, "\(label): follow-text must detach inside the bridge's scroll window")
            AppTestHarness.drainRunLoop()
        }

        expectDetach("reveal") { pdf.reveal(ReadingPosition(page: 6)) }
        expectDetach("nextPage") { pdf.nextPage() }
        expectDetach("previousPage") { pdf.previousPage() }
        expectDetach("showJump") { pdf.showJump(PDFJump(page: 8, scrollY: 0.2), flash: false) }
        expectDetach("showInPane") { pdf.showInPane(ReadingPosition(page: 5, quote: "harbor beacon")) }
        expectDetach("userBeganScrolling") { pdf.userBeganScrolling() }
        if pdf.pdfView.canGoBack {
            expectDetach("goBack") { XCTAssertTrue(pdf.goBack()) }
        }
        if pdf.pdfView.canGoForward {
            expectDetach("goForward") { XCTAssertTrue(pdf.goForward()) }
        }

        // Find shows its match asynchronously, after PDFKit finishes searching.
        let timer = armFollowGlide(pdf)
        let before = detached
        pdf.search("copper compass")
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { detached > before }, "Find must detach follow-text")
        XCTAssertFalse(timer.isValid)
        XCTAssertEqual(pdf.ttsProgrammaticUntil, .distantPast)
    }

    func testNavigationWithoutReadAloudDoesNotReportManualScroll() throws {
        let pdf = try openTenPagePDF(caseName: "pdf-tts-idle-navigate")
        var detached = 0
        pdf.onManualScrollDuringTTS = { detached += 1 }
        pdf.reveal(ReadingPosition(page: 4))
        pdf.nextPage()
        pdf.userBeganScrolling()
        AppTestHarness.drainRunLoop()
        XCTAssertEqual(detached, 0)
    }

    /// Something other than the voice moved the page mid-glide: the glide stops and follow-text detaches,
    /// so the next line does not yank the view back.
    func testSpringGlideDetachesWhenSomethingElseMovesThePage() throws {
        let pdf = try openTenPagePDF(caseName: "pdf-tts-spring-external")
        pdf.setTTSBottomInset(TTSEngine.bottomInset)
        let clip = try XCTUnwrap(pdf.enclosingScrollClip(in: pdf.pdfView))

        guard try startFollowGlide(pdf) else {
            throw XCTSkip("No follow glide started (Reduce Motion is on, or no line needed a glide)")
        }
        var detached = 0
        pdf.onManualScrollDuringTTS = { detached += 1 }
        let timer = try XCTUnwrap(pdf.ttsScrollTimer)
        // Keep the bridge's scroll window open, so only the glide's own check can notice the move.
        pdf.beginTTSProgrammaticScroll(30)
        XCTAssertEqual(detached, 0, "The voice's own glide must not detach")

        let moved = NSPoint(x: clip.bounds.origin.x, y: clip.bounds.origin.y + 60)
        clip.scroll(to: moved)
        clip.enclosingScrollView?.reflectScrolledClipView(clip)

        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) { detached > 0 && pdf.ttsScrollTimer == nil }, "An external move mid-glide must detach follow-text")
        XCTAssertFalse(timer.isValid)
        XCTAssertNil(pdf.ttsScrollTimer)
        XCTAssertFalse(pdf.ttsScrollSpring.isActive)
        XCTAssertEqual(pdf.ttsProgrammaticUntil, .distantPast, "Detaching must end the bridge's scroll window")
    }

    func testFollowTextRecenterPutsLineAbovePlayerWithoutDetaching() throws {
        let pdf = try openTenPagePDF(caseName: "pdf-tts-follow")
        pdf.setTTSBottomInset(TTSEngine.bottomInset)
        var detached = 0
        pdf.onManualScrollDuringTTS = { detached += 1 }
        let (page, chapter, segment) = try segment(for: "copper compass", pageIndex: 7, in: pdf)

        pdf.applyTTSHighlight(chapter: chapter, segment: segment, wordRangeInSegment: nil, intent: .recenter)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { pdf.ttsScrollTimer == nil })
        AppTestHarness.drainRunLoop()

        XCTAssertEqual(detached, 0, "The voice's own scrolling must not detach follow-text")
        let line = try XCTUnwrap(pdf.ttsOverlay.highlight?.sentence.first)
        let viewRect = pdf.pdfView.convert(line, from: page)
        let bounds = pdf.pdfView.bounds
        let fromTop = pdf.pdfView.isFlipped ? viewRect.midY - bounds.minY : bounds.maxY - viewRect.midY
        XCTAssertGreaterThan(fromTop, 0, "The spoken line must be on screen")
        XCTAssertLessThan(fromTop, bounds.height - TTSEngine.bottomInset, "The spoken line must sit above the player")
        let scroll = try XCTUnwrap(pdf.enclosingScrollClip(in: pdf.pdfView)?.enclosingScrollView)
        XCTAssertEqual(scroll.contentInsets.bottom, 0)
    }

    // MARK: - Helpers

    private func doc() -> ReaderDocument {
        document!
    }

    private func openTenPagePDF(caseName: String) throws -> PDFContainerViewController {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.book(id: "pdf-text-10p"))
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: caseName)
        self.staged = staged
        let seq = AppEnvironment.current.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL)
        document = doc
        windowController = wc
        XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: staged.bookFileURL.path))
        let pdf = try XCTUnwrap(wc.pdfController)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { pdf.didFinishOpeningLayout })
        wc.window?.makeKeyAndOrderFront(nil)
        AppTestHarness.drainRunLoop(cycles: 4)
        return pdf
    }

    private struct WordTarget {
        let page: PDFPage
        let pageRect: NSRect
        let viewRect: NSRect
    }

    /// Scrolls `word` on a 1-based page into the upper part of the view and returns where it is.
    private func revealWord(_ word: String, onPage number: Int, in pdf: PDFContainerViewController) throws -> WordTarget {
        let page = try XCTUnwrap(pdf.pdfView.document?.page(at: number - 1))
        let text = try XCTUnwrap(page.string) as NSString
        let range = text.range(of: word)
        XCTAssertNotEqual(range.location, NSNotFound)
        let pageRect = try XCTUnwrap(page.selection(for: range)).bounds(for: page)
        pdf.pdfView.go(to: PDFDestination(page: page, at: NSPoint(x: 0, y: pageRect.maxY + 40)))
        pdf.view.layoutSubtreeIfNeeded()
        AppTestHarness.drainRunLoop(cycles: 4)
        let viewRect = pdf.pdfView.convert(pageRect, from: page)
        XCTAssertTrue(pdf.pdfView.bounds.contains(NSPoint(x: viewRect.midX, y: viewRect.midY)), "\(word) must be on screen: \(viewRect)")
        return WordTarget(page: page, pageRect: pageRect, viewRect: viewRect)
    }

    private func segment(
        for quote: String, pageIndex: Int, in pdf: PDFContainerViewController
    ) throws -> (PDFPage, TTSChapterPlan, TTSDocumentSegment) {
        let page = try XCTUnwrap(pdf.pdfView.document?.page(at: pageIndex))
        let text = try XCTUnwrap(page.string) as NSString
        let range = text.range(of: quote)
        XCTAssertNotEqual(range.location, NSNotFound)
        let segment = TTSDocumentSegment(
            sentenceIndex: 0, text: text.substring(with: range), wordRanges: [],
            locator: .pdf(pageIndex: pageIndex, utf16Range: TTSUTF16Range(range))
        )
        let chapter = TTSChapterPlan(chapterIndex: 0, title: "Test", totalChapters: 1, segments: [segment])
        return (page, chapter, segment)
    }

    /// Asks follow-text for a short recenter glide and returns whether the spring is now running.
    private func startFollowGlide(_ pdf: PDFContainerViewController) throws -> Bool {
        for (pageNumber, quote) in [(5, "harbor beacon"), (8, "copper compass"), (3, "brown fox")] {
            // Put the line near the top, then nudge it away from eye level, so the glide is short.
            // Setup scrolls are not the reader's.
            pdf.beginTTSProgrammaticScroll(30)
            _ = try revealWord(quote, onPage: pageNumber, in: pdf)
            let clip = try XCTUnwrap(pdf.enclosingScrollClip(in: pdf.pdfView))
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: clip.bounds.origin.y + 120))
            clip.enclosingScrollView?.reflectScrolledClipView(clip)
            AppTestHarness.drainRunLoop()
            let (_, chapter, segment) = try segment(for: quote, pageIndex: pageNumber - 1, in: pdf)
            pdf.ttsFollowPlanner.reset()
            pdf.applyTTSHighlight(chapter: chapter, segment: segment, wordRangeInSegment: nil, intent: .recenter)
            if pdf.ttsScrollTimer != nil, pdf.ttsScrollSpring.isActive { return true }
        }
        return false
    }

    /// Starts a follow glide that would still be running, inside the bridge's scroll window.
    private func armFollowGlide(_ pdf: PDFContainerViewController) -> Timer {
        pdf.beginTTSProgrammaticScroll(30)
        let timer = Timer(timeInterval: 3600, repeats: false) { _ in }
        RunLoop.main.add(timer, forMode: .common)
        pdf.ttsScrollTimer = timer
        pdf.ttsScrollSpring.start(from: 0, to: 100)
        return timer
    }

    /// The bar is placed 8 pt above (or below) the selection it acts on, not a player-height away.
    private func assertSelectionBarHugs(_ selectionInView: NSRect, in pdf: PDFContainerViewController) throws {
        let window = try XCTUnwrap(pdf.view.window)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) { self.windowController?.selectionBar.isShowing == true }, "SelectionBar must show")
        let content = try XCTUnwrap(window.contentView)
        let bar = try XCTUnwrap(
            descendants(of: content).first { $0.accessibilityIdentifier() == AccessibilityID.selectionBar.rawValue },
            "SelectionBar view not found"
        )
        let barInWindow = content.convert(bar.frame, to: nil)
        let selected = pdf.pdfView.convert(selectionInView, to: nil)
        let above = barInWindow.minY - selected.maxY
        let below = selected.minY - barInWindow.maxY
        XCTAssertTrue(
            abs(above - 8) <= 2 || abs(below - 8) <= 2,
            "SelectionBar must sit 8 pt from the selection; above=\(above) below=\(below)"
        )
        XCTAssertLessThanOrEqual(abs(barInWindow.midX - selected.midX), barInWindow.width / 2, "SelectionBar must be over the selection")
    }

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap(descendants(of:))
    }

    /// Delivers real mouse events through the window, the way AppKit delivers them.
    private func sendMouse(_ steps: [(NSEvent.EventType, NSPoint)], to view: NSView, clickCount: Int = 1) throws {
        let window = try XCTUnwrap(view.window)
        var events: [NSEvent] = []
        for (type, point) in steps {
            events.append(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: view.convert(point, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: clickCount, pressure: type == .leftMouseUp ? 0 : 1
            )))
        }
        guard let first = events.first else { return }
        window.makeKeyAndOrderFront(nil)
        while NSApp.nextEvent(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp], until: .distantPast, inMode: .default, dequeue: true
        ) != nil {}
        // PDFView.mouseDown may enter a modal tracking loop; put follow-ups at the front
        // of the event queue in order so stray WindowServer events cannot preempt them.
        for follow in events.dropFirst().reversed() {
            NSApp.postEvent(follow, atStart: true)
        }
        let hit = window.contentView?.hitTest(first.locationInWindow) ?? view
        hit.mouseDown(with: first)
        while let pending = NSApp.nextEvent(
            matching: [.leftMouseDragged, .leftMouseUp], until: Date(timeIntervalSinceNow: 0.05), inMode: .default, dequeue: true
        ) {
            switch pending.type {
            case .leftMouseUp:
                hit.mouseUp(with: pending)
            case .leftMouseDragged:
                hit.mouseDragged(with: pending)
            default:
                window.sendEvent(pending)
            }
        }
        AppTestHarness.drainRunLoop()
    }
}
