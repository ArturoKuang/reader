import AppKit
import Foundation
import PDFKit
import ReaderCore
import ReaderTestSupport
import WebKit
import XCTest
@testable import Reader

/// C9.1 Deallocation tests (spec §7.9.1):
/// After closing the window and draining the main run loop twice, verifies via weak references
/// that ReaderDocument, ReaderSession, ReaderWindowController, PDFContainerViewController /
/// WebDocumentContainerViewController, PDFView / WKWebView, TTSEngine, NotePopoverController,
/// HelpCardController, PassageHelpModel, and MarkdownFileWatcher are all deallocated.
final class DeallocationTests: XCTestCase {
    private struct WeakObjectGraph {
        weak var document: ReaderDocument?
        weak var session: ReaderSession?
        weak var windowController: ReaderWindowController?
        weak var pdfController: PDFContainerViewController?
        weak var webController: WebDocumentContainerViewController?
        weak var pdfView: PDFView?
        weak var webView: WKWebView?
        weak var tts: TTSEngine?
        weak var notePopover: NotePopoverController?
        weak var helpCard: HelpCardController?
        weak var help: PassageHelpModel?
        weak var markdownWatcher: MarkdownFileWatcher?

        var aliveNames: [String] {
            var alive: [String] = []
            if document != nil { alive.append("ReaderDocument") }
            if session != nil { alive.append("ReaderSession") }
            if windowController != nil { alive.append("ReaderWindowController") }
            if pdfController != nil { alive.append("PDFContainerViewController") }
            if webController != nil { alive.append("WebDocumentContainerViewController") }
            if pdfView != nil { alive.append("PDFView") }
            if webView != nil { alive.append("WKWebView") }
            if tts != nil { alive.append("TTSEngine") }
            if notePopover != nil { alive.append("NotePopoverController") }
            if helpCard != nil { alive.append("HelpCardController") }
            if help != nil { alive.append("PassageHelpModel") }
            if markdownWatcher != nil { alive.append("MarkdownFileWatcher") }
            return alive
        }
    }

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

    // 1. Each format: PDF, EPUB, Markdown
    func testDeallocationAcrossFormats() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let formats: [CorpusFormat] = [.pdf, .epub, .markdown]
        for format in formats {
            let book = try XCTUnwrap(
                manifest.books(format: format, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first,
                "Missing text-layer Tier S book for \(format)"
            )
            try assertCleanDeallocation(book: book, mode: .sidecar, paths: paths, label: "format-\(format.rawValue)")
        }
    }

    // 2. Each storage mode: sidecar, fallback, vault
    func testDeallocationAcrossStorageModes() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(
            manifest.books(format: .epub, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first
        )
        for mode in AppStorageMode.allCases {
            try assertCleanDeallocation(book: book, mode: mode, paths: paths, label: "storage-\(mode.rawValue)")
        }
    }

    // 3. Side-by-side panes, including closing one pane
    func testDeallocationSideBySidePanesAndClosingOnePane() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let pdfBook = try XCTUnwrap(manifest.books(format: .pdf, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first)
        let epubBook = try XCTUnwrap(manifest.books(format: .epub, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first)

        let stagedPDF = try AppTestHarness.stageBook(pdfBook, mode: .sidecar, paths: paths, caseName: "dealloc-panes-pdf")
        let stagedEPUB = try AppTestHarness.stageBook(epubBook, mode: .sidecar, paths: paths, caseName: "dealloc-panes-epub")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            stagedPDF.cleanup()
            stagedEPUB.cleanup()
        }

        var primaryGraph = WeakObjectGraph()
        weak var secondDoc: ReaderDocument?
        weak var secondSession: ReaderSession?
        weak var secondWebVC: WebDocumentContainerViewController?
        weak var secondWebView: WKWebView?

        try autoreleasepool {
            let env = AppEnvironment.current
            let seq1 = env.signals.latestSeq
            let (doc, wc) = try AppTestHarness.openDocument(at: stagedPDF.openURL, timeout: 20)
            XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq1, documentPath: stagedPDF.bookFileURL.path, timeout: 20))
            primaryGraph = captureGraph(doc: doc, wc: wc)

            // Open the EPUB in a side-by-side second pane.
            let seq2 = env.signals.latestSeq
            wc.openBookInOtherPane(url: stagedEPUB.openURL, position: nil)
            XCTAssertTrue(AppTestHarness.waitUntil(timeout: 15) { wc.readingPanes.count == 2 }, "Second pane did not open")
            XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq2, documentPath: stagedEPUB.bookFileURL.path, timeout: 20))

            let pane2 = wc.readingPanes[1]
            secondDoc = pane2.document
            secondSession = pane2.session
            secondWebVC = pane2.web
            secondWebView = pane2.web?.webView
            XCTAssertNotNil(secondWebVC)
            XCTAssertNotNil(secondWebView)

            // Focus the second pane and close JUST that pane while window stays open.
            wc.focusNextPane(nil)
            wc.closePaneOrWindow(nil)
            XCTAssertEqual(wc.readingPanes.count, 1, "Closing second pane should leave 1 pane")
        }

        // Wait for the closed second pane + its document/session/WKWebView to deallocate while window is still open.
        _ = AppTestHarness.waitUntil(timeout: 3.0) {
            secondDoc == nil && secondSession == nil && secondWebVC == nil && secondWebView == nil
        }
        AppTestHarness.drainRunLoop(cycles: 2)
        var secondAlive: [String] = []
        if secondDoc != nil { secondAlive.append("second ReaderDocument") }
        if secondSession != nil { secondAlive.append("second ReaderSession") }
        if secondWebVC != nil { secondAlive.append("second WebDocumentContainerViewController") }
        if secondWebView != nil { secondAlive.append("second WKWebView") }
        XCTAssertTrue(secondAlive.isEmpty, "Closing one side-by-side pane leaked: \(secondAlive.joined(separator: ", "))")

        // Now close the window and verify the primary graph deallocates completely.
        AppTestHarness.closeAllOpenDocuments()
        assertGraphDeallocated(primaryGraph, label: "side-by-side-primary")
    }

    // 3b. Splitting the same PDF pane side-by-side and closing the split pane
    func testDeallocationSplitPDFPaneAndClosingIt() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let pdfBook = try XCTUnwrap(manifest.books(format: .pdf, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first)

        let stagedPDF = try AppTestHarness.stageBook(pdfBook, mode: .sidecar, paths: paths, caseName: "dealloc-split-pdf")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            stagedPDF.cleanup()
        }

        var primaryGraph = WeakObjectGraph()
        weak var splitPDFVC: PDFContainerViewController?
        weak var splitPDFView: PDFView?
        weak var splitPDFDocument: PDFDocument?

        try autoreleasepool {
            let env = AppEnvironment.current
            let seq1 = env.signals.latestSeq
            let (doc, wc) = try AppTestHarness.openDocument(at: stagedPDF.openURL, timeout: 20)
            XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq1, documentPath: stagedPDF.bookFileURL.path, timeout: 20))
            primaryGraph = captureGraph(doc: doc, wc: wc)

            wc.splitSideBySide(nil)
            XCTAssertEqual(wc.readingPanes.count, 2, "Split should open a second PDF pane")
            let pane2 = wc.readingPanes[1]
            splitPDFVC = pane2.pdf
            splitPDFView = pane2.pdf?.pdfView
            splitPDFDocument = pane2.pdf?.pdfView.document
            XCTAssertNotNil(splitPDFVC)
            XCTAssertNotNil(splitPDFView)
            XCTAssertNotNil(splitPDFDocument)

            wc.focusNextPane(nil)
            wc.closePaneOrWindow(nil)
            XCTAssertEqual(wc.readingPanes.count, 1, "Closing split pane should leave 1 pane")
        }

        _ = AppTestHarness.waitUntil(timeout: 3.0) {
            splitPDFVC == nil && splitPDFView == nil && splitPDFDocument == nil
        }
        AppTestHarness.drainRunLoop(cycles: 2)
        var splitAlive: [String] = []
        if splitPDFVC != nil { splitAlive.append("split PDFContainerViewController") }
        if splitPDFView != nil { splitAlive.append("split PDFView") }
        if splitPDFDocument != nil { splitAlive.append("split PDFDocument") }
        XCTAssertTrue(splitAlive.isEmpty, "Closing split PDF pane leaked: \(splitAlive.joined(separator: ", "))")

        AppTestHarness.closeAllOpenDocuments()
        assertGraphDeallocated(primaryGraph, label: "split-pdf-primary")
    }

    // 4. Switching documents in the same window (replacing the inactive pane with a third document)
    func testDeallocationSwitchingDocumentsInSameWindow() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let bookA = try XCTUnwrap(manifest.books(format: .pdf, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first)
        let bookB = try XCTUnwrap(manifest.books(format: .epub, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first)
        let bookC = try XCTUnwrap(manifest.books(format: .markdown, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first)

        let stagedA = try AppTestHarness.stageBook(bookA, mode: .sidecar, paths: paths, caseName: "dealloc-switch-a")
        let stagedB = try AppTestHarness.stageBook(bookB, mode: .sidecar, paths: paths, caseName: "dealloc-switch-b")
        let stagedC = try AppTestHarness.stageBook(bookC, mode: .sidecar, paths: paths, caseName: "dealloc-switch-c")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            stagedA.cleanup()
            stagedB.cleanup()
            stagedC.cleanup()
        }

        var graphA = WeakObjectGraph()
        weak var docB: ReaderDocument?
        weak var sessionB: ReaderSession?
        weak var webVCB: WebDocumentContainerViewController?
        weak var webViewB: WKWebView?
        weak var docC: ReaderDocument?
        weak var sessionC: ReaderSession?
        weak var webVCC: WebDocumentContainerViewController?
        weak var webViewC: WKWebView?
        weak var watcherC: MarkdownFileWatcher?

        try autoreleasepool {
            let env = AppEnvironment.current
            let seqA = env.signals.latestSeq
            let (doc, wc) = try AppTestHarness.openDocument(at: stagedA.openURL, timeout: 20)
            XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seqA, documentPath: stagedA.bookFileURL.path, timeout: 20))
            graphA = captureGraph(doc: doc, wc: wc)

            // Open B in second pane.
            let seqB = env.signals.latestSeq
            wc.openBookInOtherPane(url: stagedB.openURL, position: nil)
            XCTAssertTrue(AppTestHarness.waitUntil(timeout: 15) { wc.readingPanes.count == 2 })
            XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seqB, documentPath: stagedB.bookFileURL.path, timeout: 20))
            docB = wc.readingPanes[1].document
            sessionB = wc.readingPanes[1].session
            webVCB = wc.readingPanes[1].web
            webViewB = wc.readingPanes[1].web?.webView

            // Switch second pane from B to C in the same window.
            let seqC = env.signals.latestSeq
            wc.openBookInOtherPane(url: stagedC.openURL, position: nil)
            XCTAssertTrue(AppTestHarness.waitUntil(timeout: 15) {
                wc.readingPanes.count == 2 && wc.readingPanes[1].session.isMarkdown
            })
            XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seqC, documentPath: stagedC.bookFileURL.path, timeout: 20))
            docC = wc.readingPanes[1].document
            sessionC = wc.readingPanes[1].session
            webVCC = wc.readingPanes[1].web
            webViewC = wc.readingPanes[1].web?.webView
            watcherC = wc.readingPanes[1].web?.watcher
        }

        // B was switched out in the same window and must already be deallocated.
        _ = AppTestHarness.waitUntil(timeout: 3.0) {
            docB == nil && sessionB == nil && webVCB == nil && webViewB == nil
        }
        AppTestHarness.drainRunLoop(cycles: 2)
        var switchedOutAlive: [String] = []
        if docB != nil { switchedOutAlive.append("switched-out ReaderDocument") }
        if sessionB != nil { switchedOutAlive.append("switched-out ReaderSession") }
        if webVCB != nil { switchedOutAlive.append("switched-out WebDocumentContainerViewController") }
        if webViewB != nil { switchedOutAlive.append("switched-out WKWebView") }
        XCTAssertTrue(switchedOutAlive.isEmpty, "Switching document in same window leaked: \(switchedOutAlive.joined(separator: ", "))")

        // Close window and verify both A and C deallocate.
        AppTestHarness.closeAllOpenDocuments()
        assertGraphDeallocated(graphA, label: "switch-doc-A")
        _ = AppTestHarness.waitUntil(timeout: 3.0) {
            docC == nil && sessionC == nil && webVCC == nil && webViewC == nil && watcherC == nil
        }
        AppTestHarness.drainRunLoop(cycles: 2)
        var cAlive: [String] = []
        if docC != nil { cAlive.append("docC ReaderDocument") }
        if sessionC != nil { cAlive.append("docC ReaderSession") }
        if webVCC != nil { cAlive.append("docC WebDocumentContainerViewController") }
        if webViewC != nil { cAlive.append("docC WKWebView") }
        if watcherC != nil { cAlive.append("docC MarkdownFileWatcher") }
        XCTAssertTrue(cAlive.isEmpty, "Closing window after switch leaked docC: \(cAlive.joined(separator: ", "))")
    }

    // 5. Closing during Read Aloud
    func testDeallocationClosingDuringReadAloud() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.books(format: .pdf, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first)
        try assertCleanDeallocation(book: book, mode: .sidecar, paths: paths, label: "closing-during-tts") { doc, wc in
            let pane = try XCTUnwrap(wc.activePaneController)
            let seq = AppEnvironment.current.signals.latestSeq
            wc.startReading(.viewport, in: pane, key: nil)
            _ = AppTestHarness.waitForSignal(ReaderSignals.ttsFirstAudio, since: seq, documentPath: doc.session?.bookURL.path, timeout: 15)
            // Intentionally do NOT call tts.stop() — close the window while Read Aloud is actively playing!
        }
    }

    // 6. Closing with a note popover open (and selection bar shown)
    func testDeallocationClosingWithNotePopoverOpen() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.books(format: .markdown, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first)
        let quote = try XCTUnwrap(book.expect.quotes?.first)
        try assertCleanDeallocation(book: book, mode: .sidecar, paths: paths, label: "closing-with-note-popover") { doc, wc in
            let session = try XCTUnwrap(doc.session)
            session.selection = SelectionContext(
                text: quote.quote,
                page: nil,
                cfi: session.currentLocation(),
                section: session.sectionTitle,
                prefix: quote.prefix,
                suffix: quote.suffix,
                sentence: quote.sentence,
                rects: [],
                ttsStart: nil
            )
            session.addNote(body: "Note left open on close")
            AppTestHarness.drainRunLoop(cycles: 2)
            // Intentionally leave the note popover open and close the window directly!
        }
    }

    // Closing while the tutor is still working on the selected passage.
    func testDeallocationClosingWithHelpOpen() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        for format in [CorpusFormat.pdf, .markdown] {
            let book = try XCTUnwrap(manifest.books(format: format, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first)
            let quote = try XCTUnwrap(book.expect.quotes?.first)
            try assertCleanDeallocation(book: book, mode: .sidecar, paths: paths, label: "closing-with-help-\(format.rawValue)") { doc, wc in
                let session = try XCTUnwrap(doc.session)
                let selection = SelectionContext(
                    text: quote.quote, page: quote.page, cfi: nil, section: nil, prefix: quote.prefix, suffix: quote.suffix,
                    sentence: quote.sentence, rects: [], ttsStart: nil
                )
                wc.helpCard.open(PassageHelpModel(selection: selection, session: session, size: .sentence), in: try XCTUnwrap(wc.activePaneController), window: wc)
                wc.helpCard.model?.start()
                XCTAssertTrue(wc.helpCard.isShowing)
                AppTestHarness.drainRunLoop(cycles: 2)
            }
        }
    }

    // 7. Closing with a find in progress (both PDF and Web)
    func testDeallocationClosingWithFindInProgress() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        for format in [CorpusFormat.pdf, CorpusFormat.epub] {
            let book = try XCTUnwrap(manifest.books(format: format, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first)
            let quote = try XCTUnwrap(book.expect.quotes?.first)
            try assertCleanDeallocation(book: book, mode: .sidecar, paths: paths, label: "closing-during-find-\(format.rawValue)") { _, wc in
                wc.find(nil)
                wc.pdfController?.search(quote.quote, explicitAdvance: false)
                wc.webController?.search(quote.quote, explicitAdvance: false)
                AppTestHarness.drainRunLoop(cycles: 1)
                // Intentionally close window while find bar and search are active!
            }
        }
    }

    // MARK: - Helpers

    private func assertCleanDeallocation(
        book: CorpusBook,
        mode: AppStorageMode,
        paths: CorpusPaths,
        label: String,
        beforeClose: ((ReaderDocument, ReaderWindowController) throws -> Void)? = nil
    ) throws {
        AppTestHarness.resetIsolatedAppState()
        let staged = try AppTestHarness.stageBook(book, mode: mode, paths: paths, caseName: "dealloc-\(label)")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        var graph = WeakObjectGraph()
        try autoreleasepool {
            let env = AppEnvironment.current
            let seq = env.signals.latestSeq
            let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
            XCTAssertNotNil(
                AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: staged.bookFileURL.path, timeout: 20),
                "Timed out waiting for firstDrawn in \(label)"
            )
            if let session = doc.session, session.bookText == nil {
                _ = AppTestHarness.waitForSignal(ReaderSignals.bookTextReady, since: seq, documentPath: staged.bookFileURL.path, timeout: 20)
            }
            graph = captureGraph(doc: doc, wc: wc)
            if book.format == .markdown {
                XCTAssertNotNil(graph.markdownWatcher, "Markdown document must have a MarkdownFileWatcher")
            }
            try beforeClose?(doc, wc)
            graph.help = wc.helpCard.model
            AppTestHarness.closeDocument(doc, windowController: wc)
        }

        assertGraphDeallocated(graph, label: label)
        try staged.hashGuard.verify()
    }

    private func captureGraph(doc: ReaderDocument, wc: ReaderWindowController) -> WeakObjectGraph {
        var graph = WeakObjectGraph()
        graph.document = doc
        graph.session = doc.session
        graph.windowController = wc
        graph.pdfController = wc.pdfController
        graph.webController = wc.webController
        graph.pdfView = wc.pdfController?.pdfView
        graph.webView = wc.webController?.webView
        graph.tts = wc.tts
        graph.notePopover = wc.notePopover
        graph.helpCard = wc.helpCard
        graph.markdownWatcher = wc.webController?.watcher
        return graph
    }

    private func assertGraphDeallocated(
        _ graph: WeakObjectGraph,
        label: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        // Drain main run loop twice (spec §7.9.1) and allow async AppKit/WebKit teardown callbacks to run.
        AppTestHarness.drainRunLoop(cycles: 2)
        _ = AppTestHarness.waitUntil(timeout: 3.0) { graph.aliveNames.isEmpty }
        AppTestHarness.drainRunLoop(cycles: 2)

        let alive = graph.aliveNames
        if !alive.isEmpty {
            AppTestHarness.failWithEvidence(
                caseName: "dealloc-\(label)",
                bookID: label,
                storageMode: "deallocation",
                step: "weakRefCheck",
                expected: "all objects deallocated",
                actual: "still alive: \(alive.joined(separator: ", "))",
                file: file,
                line: line
            )
        }
    }
}
