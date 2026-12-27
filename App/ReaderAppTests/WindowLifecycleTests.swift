import AppKit
import Foundation
import ReaderCore
import ReaderSync
import ReaderTestSupport
import XCTest
@testable import Reader

/// Regression tests for window close / termination lifecycle safety.
/// Specifically guards against AppKit delivering `windowDidResignKey(_:)` (and other
/// delegate/async callbacks) during `-[NSWindow _close]` / `-[NSWindow _closeForTermination]`
/// after `windowWillClose(_:)` has already emptied `readingPanes`.
final class WindowLifecycleTests: XCTestCase {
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

    func testWindowWillCloseFollowedByResignKeyAndPostCloseCallbacksDoesNotCrash() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(
            manifest.books(format: .pdf, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first
        )
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "lifecycle-resign-key-after-close")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        weak var weakDoc: ReaderDocument?
        weak var weakSession: ReaderSession?
        weak var weakWC: ReaderWindowController?

        try autoreleasepool {
            let env = AppEnvironment.current
            let seq = env.signals.latestSeq
            let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
            XCTAssertNotNil(
                AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: staged.bookFileURL.path, timeout: 20)
            )
            let window = try XCTUnwrap(wc.window)
            weakDoc = doc
            weakSession = doc.session
            weakWC = wc

            XCTAssertNotNil(wc.session)
            XCTAssertTrue(window.delegate === wc)

            // Close the window so windowWillClose(_:) tears down panes and detaches delegates.
            window.close()

            XCTAssertTrue(wc.readingPanes.isEmpty, "windowWillClose must clear readingPanes")
            XCTAssertNil(wc.session, "session must be nil after windowWillClose clears readingPanes")
            XCTAssertNil(window.delegate, "windowWillClose must detach window.delegate before AppKit finishes closing")
            let ttsCleared = MainActor.assumeIsolated {
                wc.tts.onToast == nil && wc.tts.onStateChange == nil && wc.tts.bridge == nil
            }
            XCTAssertTrue(ttsCleared, "windowWillClose must clear TTS callbacks and bridge")

            // Deterministically replay the AppKit _finishClosingWindow -> resignKeyWindow sequence
            // and other post-close entry points that previously trapped in session.getter.
            window.resignKey()
            wc.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window))
            wc.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
            wc.windowDidResize(Notification(name: NSWindow.didResizeNotification, object: window))
            wc.windowDidMove(Notification(name: NSWindow.didMoveNotification, object: window))
            wc.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: window))
            wc.flushPendingEdits()
            wc.applyChrome()
            wc.updateTTSTheme()
            doc.refreshSubtitle()
            doc.flushForTermination()

            let toggleItem = NSMenuItem(
                title: "Toggle Sidebar",
                action: #selector(ReaderWindowController.toggleSidebar(_:)),
                keyEquivalent: ""
            )
            XCTAssertFalse(wc.validateMenuItem(toggleItem), "validateMenuItem must return false after close")
            XCTAssertEqual(wc.readingLayout, .single)

            doc.close()
        }

        AppTestHarness.drainRunLoop(cycles: 2)
        _ = AppTestHarness.waitUntil(timeout: 3.0) {
            weakDoc == nil && weakSession == nil && weakWC == nil
        }
        AppTestHarness.drainRunLoop(cycles: 2)

        XCTAssertNil(weakDoc, "ReaderDocument leaked after close")
        XCTAssertNil(weakSession, "ReaderSession leaked after close")
        XCTAssertNil(weakWC, "ReaderWindowController leaked after close")
        try staged.hashGuard.verify()
    }

    func testClosingActivatedKeyWindowDuringTerminationPathDoesNotCrash() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(
            manifest.books(format: .pdf, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first
        )
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "lifecycle-close-key-window")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        weak var weakWC: ReaderWindowController?

        try autoreleasepool {
            let env = AppEnvironment.current
            let seq = env.signals.latestSeq
            let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
            XCTAssertNotNil(
                AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: staged.bookFileURL.path, timeout: 20)
            )
            let window = try XCTUnwrap(wc.window)
            weakWC = wc

            // Attempt to make the window genuinely key (as in foreground ⌘Q / ⌘W).
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            AppTestHarness.drainRunLoop(cycles: 2)

            // Simulate NSApplication.terminate: flushForTermination followed by window close.
            doc.flushForTermination()
            window.close()
            doc.close()
        }

        AppTestHarness.drainRunLoop(cycles: 2)
        _ = AppTestHarness.waitUntil(timeout: 3.0) { weakWC == nil }
        AppTestHarness.drainRunLoop(cycles: 2)
        XCTAssertNil(weakWC, "ReaderWindowController leaked after key-window close")
        try staged.hashGuard.verify()
    }

    func testWindowDidResignKeyStopsPublishingWhenAnotherWindowShowsSameSession() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(
            manifest.books(format: .pdf, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first
        )
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "lifecycle-resign-key-two-windows")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        try autoreleasepool {
            let env = AppEnvironment.current
            let seq = env.signals.latestSeq
            let (doc, wc1) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
            XCTAssertNotNil(
                AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: staged.bookFileURL.path, timeout: 20)
            )
            let session = try XCTUnwrap(doc.session)

            let wc2 = ReaderWindowController(session: session)
            doc.addWindowController(wc2)
            wc2.attachHostDocument()
            wc2.showWindow(nil)

            XCTAssertTrue(wc1.otherWindowShows(session))
            XCTAssertTrue(wc1.readingPanes[0].controller.publishesPosition)

            let window1 = try XCTUnwrap(wc1.window)
            wc1.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification, object: window1))
            XCTAssertFalse(
                wc1.readingPanes[0].controller.publishesPosition,
                "An open window that resigns key while another window shows the same session must stop publishing position"
            )

            wc2.window?.close()
            wc1.window?.close()
            doc.close()
        }

        try staged.hashGuard.verify()
    }

    func testOpenForPaneSkipsStandaloneWindowAndPreservesVaultDocID() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(
            manifest.books(format: .pdf, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first
        )
        let staged = try AppTestHarness.stageBook(book, mode: .vault, paths: paths, caseName: "lifecycle-pane-vault-docid")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        let expectedPDFID = PDFIdentity.scan(try Data(contentsOf: staged.bookFileURL))
        let openedExpectation = expectation(description: "openForPane completes")
        var paneDocument: ReaderDocument?
        ReaderDocument.openForPane(url: staged.openURL) { doc in
            paneDocument = doc
            openedExpectation.fulfill()
        }
        wait(for: [openedExpectation], timeout: 20)

        let doc = try XCTUnwrap(paneDocument)
        XCTAssertTrue(doc.windowControllers.isEmpty, "openForPane must not spawn a standalone window")
        let session = try XCTUnwrap(doc.session)
        XCTAssertEqual(session.package.notes.frontMatter.pdfID, expectedPDFID)
        XCTAssertNotNil(session.vaultBridge, "vault session must wire vaultBridge for persistence and tutor logs")

        let index = LibraryIndex.load(from: AppEnvironment.current.paths.indexFile, fs: AppEnvironment.current.fs)
        let entry = try XCTUnwrap(index.documents.first { $0.bookPath == staged.bookFileURL.path })
        XCTAssertEqual(entry.pdfID, expectedPDFID)

        doc.close()
        try staged.hashGuard.verify()
    }

    // MARK: - Ported E2E Lifecycle & Persistence Scenarios

    func testOpenSameBookTwiceFocusesExistingDocumentAndWindow() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.book(id: "pdf-text-10p"))
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "e2e-open-twice")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        let seq = AppEnvironment.current.signals.latestSeq
        let (doc1, wc1) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        XCTAssertNotNil(
            AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: staged.bookFileURL.path, timeout: 20)
        )
        XCTAssertEqual(NSDocumentController.shared.documents.count, 1)
        XCTAssertEqual(doc1.windowControllers.count, 1)

        let (doc2, wc2) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        XCTAssertTrue(doc2 === doc1, "Opening the same book twice must reuse the existing document")
        XCTAssertTrue(wc2 === wc1, "Opening the same book twice must focus the existing window")
        XCTAssertEqual(NSDocumentController.shared.documents.count, 1)
        XCTAssertEqual(doc1.windowControllers.count, 1)

        doc1.close()
        try staged.hashGuard.verify()
    }

    func testReaderDeepLinkNavigatesWhenOpenAndReopensWhenClosed() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.book(id: "pdf-text-10p"))
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "e2e-reader-url")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        let delegate = try XCTUnwrap(NSApp.delegate as? AppDelegate)
        let seq1 = AppEnvironment.current.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        XCTAssertNotNil(
            AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq1, documentPath: staged.bookFileURL.path, timeout: 20)
        )
        let session = try XCTUnwrap(doc.session)
        let quote = try XCTUnwrap(book.expect.quotes?.first)
        session.selection = SelectionContext(
            text: quote.quote,
            page: 3,
            cfi: nil,
            section: nil,
            prefix: quote.prefix,
            suffix: quote.suffix,
            sentence: quote.sentence,
            rects: []
        )
        session.highlight(color: 3)
        let highlightID = try XCTUnwrap(session.highlights.first?.id)
        doc.save(nil)
        XCTAssertEqual(session.highlights.count, 1)

        wc.reveal(ReadingPosition(page: 1))
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { session.page == 1 })

        var components = URLComponents()
        components.scheme = "reader"
        components.host = "open"
        components.queryItems = [
            URLQueryItem(name: "path", value: staged.bookFileURL.path),
            URLQueryItem(name: "loc", value: "page=3"),
            URLQueryItem(name: "id", value: highlightID),
        ]
        let deepLink = try XCTUnwrap(components.url)

        // 1. Deep link while open jumps to page 3.
        delegate.application(NSApp, open: [deepLink])
        XCTAssertTrue(
            AppTestHarness.waitUntil(timeout: 10) { session.page == 3 },
            "reader:// deep link must jump an already-open book to page 3"
        )

        // 2. Close the book, then open via deep link.
        wc.window?.close()
        doc.close()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { NSDocumentController.shared.documents.isEmpty })

        let seq2 = AppEnvironment.current.signals.latestSeq
        delegate.application(NSApp, open: [deepLink])
        XCTAssertNotNil(
            AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq2, documentPath: staged.bookFileURL.path, timeout: 20)
        )
        let reopenedDoc = try XCTUnwrap(NSDocumentController.shared.documents.first as? ReaderDocument)
        let reopenedSession = try XCTUnwrap(reopenedDoc.session)
        XCTAssertEqual(NSDocumentController.shared.documents.count, 1)
        XCTAssertTrue(
            AppTestHarness.waitUntil(timeout: 10) { reopenedSession.page == 3 },
            "reader:// deep link must reopen closed book at page 3"
        )
        XCTAssertEqual(reopenedSession.highlights.count, 1)
        XCTAssertEqual(reopenedSession.highlights.first?.id, highlightID)

        reopenedDoc.close()
        try staged.hashGuard.verify()
    }

    func testTerminationFlushPersistsUnsavedHighlightAcrossReopen() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.book(id: "pdf-text-10p"))
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "e2e-quit-unsaved")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        let seq1 = AppEnvironment.current.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        XCTAssertNotNil(
            AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq1, documentPath: staged.bookFileURL.path, timeout: 20)
        )
        let session = try XCTUnwrap(doc.session)
        let quote = try XCTUnwrap(book.expect.quotes?.first)
        session.selection = SelectionContext(
            text: quote.quote,
            page: 3,
            cfi: nil,
            section: nil,
            prefix: quote.prefix,
            suffix: quote.suffix,
            sentence: quote.sentence,
            rects: []
        )
        session.highlight(color: 2)
        XCTAssertEqual(session.highlights.count, 1)
        XCTAssertTrue(doc.isDocumentEdited, "Highlight without explicit save should mark document dirty")

        // Simulate app termination flushing unsaved edits without calling save(nil).
        doc.flushForTermination()
        wc.window?.close()
        doc.close()

        let seq2 = AppEnvironment.current.signals.latestSeq
        let (reopenedDoc, _) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        XCTAssertNotNil(
            AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq2, documentPath: staged.bookFileURL.path, timeout: 20)
        )
        let reopenedSession = try XCTUnwrap(reopenedDoc.session)
        XCTAssertEqual(reopenedSession.highlights.count, 1)
        XCTAssertEqual(reopenedSession.highlights.first?.color, 2)

        reopenedDoc.close()
        try staged.hashGuard.verify()
    }

    func testVaultLinkEditAndUnlinkPreservesBookAndSwitchesStorageMode() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.book(id: "pdf-text-10p"))
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "e2e-vault-link-unlink")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        let fm = FileManager.default
        let vaultRoot = staged.caseDir.appendingPathComponent("LinkedVault", isDirectory: true)
        let vaultBookFolder = vaultRoot.appendingPathComponent("Books/\(book.id)", isDirectory: true)
        try fm.createDirectory(at: vaultRoot.appendingPathComponent(".obsidian", isDirectory: true), withIntermediateDirectories: true)
        try fm.createDirectory(at: vaultBookFolder.appendingPathComponent("notes", isDirectory: true), withIntermediateDirectories: true)

        // 1. Open in sidecar mode, highlight, save, link vault.
        let seq1 = AppEnvironment.current.signals.latestSeq
        let (doc1, wc1) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        XCTAssertNotNil(
            AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq1, documentPath: staged.bookFileURL.path, timeout: 20)
        )
        let session1 = try XCTUnwrap(doc1.session)
        XCTAssertFalse(session1.usesVault)
        let quote1 = try XCTUnwrap(book.expect.quotes?.first)
        session1.selection = SelectionContext(
            text: quote1.quote,
            page: 3,
            cfi: nil,
            section: nil,
            prefix: quote1.prefix,
            suffix: quote1.suffix,
            sentence: quote1.sentence,
            rects: []
        )
        session1.highlight(color: 1)
        doc1.save(nil)
        XCTAssertEqual(session1.highlights.count, 1)

        XCTAssertTrue(wc1.applyVaultLink(folderPath: vaultBookFolder.path))
        XCTAssertTrue(session1.notice?.contains("Linked") == true)
        wc1.window?.close()
        doc1.close()

        // 2. Reopen in vault mode, add second highlight, save, then unlink.
        let seq2 = AppEnvironment.current.signals.latestSeq
        let (doc2, wc2) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        XCTAssertNotNil(
            AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq2, documentPath: staged.bookFileURL.path, timeout: 20)
        )
        let session2 = try XCTUnwrap(doc2.session)
        XCTAssertTrue(session2.usesVault, "Reopening after applyVaultLink must switch to vault mode")
        XCTAssertEqual(session2.highlights.count, 1)

        let quote2 = book.expect.quotes?.dropFirst().first?.quote ?? "Second quote for vault verification"
        session2.selection = SelectionContext(
            text: quote2,
            page: 4,
            cfi: nil,
            section: nil,
            prefix: "",
            suffix: "",
            sentence: quote2,
            rects: []
        )
        session2.highlight(color: 4)
        doc2.save(nil)
        XCTAssertEqual(session2.highlights.count, 2)

        wc2.linkVaultFolder(nil)
        XCTAssertTrue(session2.notice?.contains("Unlinked") == true)
        wc2.window?.close()
        doc2.close()

        // 3. Reopen back in sidecar mode.
        let seq3 = AppEnvironment.current.signals.latestSeq
        let (doc3, wc3) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        XCTAssertNotNil(
            AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq3, documentPath: staged.bookFileURL.path, timeout: 20)
        )
        let session3 = try XCTUnwrap(doc3.session)
        XCTAssertFalse(session3.usesVault, "Reopening after unlink must return to sidecar mode")

        wc3.window?.close()
        doc3.close()
        try staged.hashGuard.verify()
    }

    #if READER_E2E
    func testE2EAppStateReportsIdleSettledForVerifyDriver() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.book(id: "pdf-text-10p"))
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "qa-e2e-idle-state")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        let seq = AppEnvironment.current.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        XCTAssertNotNil(
            AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: staged.bookFileURL.path, timeout: 20)
        )

        let state = E2EMetricsAndSnapshot.state()
        XCTAssertTrue(state.idle.settled, "E2EAppState.idle.settled must be true once the PDF has drawn (required by reader-verify)")
        XCTAssertFalse(state.idle.webLoading)
        XCTAssertEqual(state.documents.count, 1)

        wc.window?.close()
        doc.close()
        try staged.hashGuard.verify()
    }
    #endif

    func testPolymorphicPaneActionsAndSyncedAnnotationProjection() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.book(id: "pdf-text-10p"))
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "qa-pane-and-sync-projection")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        let seq = AppEnvironment.current.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        XCTAssertNotNil(
            AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: staged.bookFileURL.path, timeout: 20)
        )
        let session = try XCTUnwrap(doc.session)

        // 1. Polymorphic ReadingPaneContent actions (zoom & page navigation).
        let baseZoom = session.zoom
        wc.zoomIn(nil)
        XCTAssertGreaterThan(session.zoom, baseZoom, "Polymorphic zoomIn must increase zoom on PDF pane")
        wc.actualSize(nil)
        XCTAssertEqual(session.zoom, 1.0, accuracy: 0.05)
        wc.nextPage(nil)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { session.page >= 2 }, "Polymorphic nextPage must advance PDF page")
        wc.previousPage(nil)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { session.page == 1 }, "Polymorphic previousPage must return to page 1")

        // 2. VaultRecordProjector -> ReaderSession.applySyncedAnnotations (insert + tombstone).
        let syncedHighlight = HighlightEntry(id: "h_sync_1", color: 2, page: 3, quote: "brown fox", noteID: "n_sync_1")
        let syncedNote = NoteEntry(id: "n_sync_1", page: 3, quote: "brown fox", body: "Synced from phone")
        let records = [
            RecordEnvelope(
                bookId: "sha256:test",
                kind: .highlight,
                recordId: "h_sync_1",
                version: 1,
                baseVersion: 0,
                deleted: false,
                deviceId: "dev_phone",
                changeId: "chg_1",
                clientTime: "2026-01-01T00:00:00Z",
                seq: 1,
                payload: RecordAdapter.highlightPayload(syncedHighlight),
                conflict: nil
            ),
            RecordEnvelope(
                bookId: "sha256:test",
                kind: .note,
                recordId: "n_sync_1",
                version: 1,
                baseVersion: 0,
                deleted: false,
                deviceId: "dev_phone",
                changeId: "chg_2",
                clientTime: "2026-01-01T00:00:00Z",
                seq: 2,
                payload: RecordAdapter.notePayload(syncedNote, highlightId: "h_sync_1"),
                conflict: nil
            ),
        ]
        VaultRecordProjector.shared.apply(records: records, to: session)
        XCTAssertEqual(session.highlights.first(where: { $0.id == "h_sync_1" })?.noteID, "n_sync_1")
        XCTAssertEqual(session.notes.first(where: { $0.id == "n_sync_1" })?.body, "Synced from phone")
        XCTAssertTrue(doc.isDocumentEdited, "applySyncedAnnotations must mark document dirty")

        let deleteRecord = RecordEnvelope(
            bookId: "sha256:test",
            kind: .highlight,
            recordId: "h_sync_1",
            version: 2,
            baseVersion: 1,
            deleted: true,
            deviceId: "dev_phone",
            changeId: "chg_3",
            clientTime: "2026-01-01T00:01:00Z",
            seq: 3,
            payload: nil,
            conflict: nil
        )
        VaultRecordProjector.shared.apply(records: [deleteRecord], to: session)
        XCTAssertNil(session.highlights.first(where: { $0.id == "h_sync_1" }))
        XCTAssertTrue(session.deletedAnnotationIDs.contains("h_sync_1"))

        wc.window?.close()
        doc.close()
        try staged.hashGuard.verify()
    }

    // MARK: - Reading Position Reopen Restoration

    func testReopenPDFRestoresSavedPageAndScrollInSidecarMode() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.book(id: "pdf-text-10p"))
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "reopen-pdf-sidecar")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        // 1. Open, navigate to page 5 mid-page at fitWidth, and close.
        let seq1 = AppEnvironment.current.signals.latestSeq
        let (doc1, wc1) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        XCTAssertNotNil(
            AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq1, documentPath: staged.bookFileURL.path, timeout: 20)
        )
        let session1 = try XCTUnwrap(doc1.session)
        let pdf1 = try XCTUnwrap(wc1.pdfController)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { pdf1.didFinishOpeningLayout && !session1.viewRestorePending })

        wc1.fitWidth(nil)
        wc1.reveal(ReadingPosition(page: 5, scrollY: 0.45))
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) {
            pdf1.displayedPageNumber() == 5 && session1.page == 5
        }, "PDF must navigate to page 5 before closing")
        let expectedScroll = pdf1.currentPosition().scrollY ?? 0.45

        wc1.window?.close()
        doc1.close()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { NSDocumentController.shared.documents.isEmpty })

        let stateURL = staged.bookFileURL.deletingPathExtension().appendingPathExtension("reader").appendingPathComponent("state.json")
        let savedBeforeReopen = try JSONDecoder().decode(ViewState.self, from: Data(contentsOf: stateURL))
        XCTAssertEqual(savedBeforeReopen.page, 5, "Closing PDF must persist page 5 to state.json")
        XCTAssertEqual(savedBeforeReopen.fitMode, .fitWidth)
        XCTAssertEqual(savedBeforeReopen.scrollY ?? -1, expectedScroll, accuracy: 0.08)

        // 2. Reopen and confirm the PDF lands on page 5 with the saved scroll and never overwrites state.json with page 1.
        let seq2 = AppEnvironment.current.signals.latestSeq
        let (doc2, wc2) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        XCTAssertNotNil(
            AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq2, documentPath: staged.bookFileURL.path, timeout: 20)
        )
        let session2 = try XCTUnwrap(doc2.session)
        let pdf2 = try XCTUnwrap(wc2.pdfController)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) {
            pdf2.didFinishOpeningLayout && !session2.viewRestorePending && pdf2.displayedPageNumber() == 5
        }, "Reopened PDF must restore page 5 (got session.page=\(session2.page), displayed=\(pdf2.displayedPageNumber()))")
        XCTAssertEqual(session2.page, 5)
        XCTAssertEqual(session2.fitMode, .fitWidth)
        let restoredScroll = pdf2.currentPosition().scrollY ?? 0
        XCTAssertEqual(restoredScroll, expectedScroll, accuracy: 0.15, "Reopened PDF must restore scroll offset within page 5")

        // Let any debounced view-state timers settle and verify disk state stays on page 5.
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        let stateAfterSettle = try JSONDecoder().decode(ViewState.self, from: Data(contentsOf: stateURL))
        XCTAssertEqual(stateAfterSettle.page, 5, "Opening layout must not overwrite state.json back to page 1")

        wc2.window?.close()
        doc2.close()
        try staged.hashGuard.verify()
    }

    func testReopenPDFInVaultModeRestoresPageAndViewSettings() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.book(id: "pdf-text-10p"))
        let staged = try AppTestHarness.stageBook(book, mode: .vault, paths: paths, caseName: "reopen-pdf-vault")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        let seq1 = AppEnvironment.current.signals.latestSeq
        let (doc1, wc1) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        XCTAssertNotNil(
            AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq1, documentPath: staged.bookFileURL.path, timeout: 20)
        )
        let session1 = try XCTUnwrap(doc1.session)
        let pdf1 = try XCTUnwrap(wc1.pdfController)
        XCTAssertTrue(session1.usesVault)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { pdf1.didFinishOpeningLayout && !session1.viewRestorePending })

        session1.setContinuous(false)
        pdf1.applyDisplayMode()
        session1.setSidebar(.tableOfContents)
        wc1.reveal(ReadingPosition(page: 6))
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) {
            pdf1.displayedPageNumber() == 6 && session1.page == 6
        })

        wc1.window?.close()
        doc1.close()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { NSDocumentController.shared.documents.isEmpty })

        let seq2 = AppEnvironment.current.signals.latestSeq
        let (doc2, wc2) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        XCTAssertNotNil(
            AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq2, documentPath: staged.bookFileURL.path, timeout: 20)
        )
        let session2 = try XCTUnwrap(doc2.session)
        let pdf2 = try XCTUnwrap(wc2.pdfController)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) {
            pdf2.didFinishOpeningLayout && !session2.viewRestorePending && pdf2.displayedPageNumber() == 6
        }, "Reopened vault PDF must restore page 6 (got session.page=\(session2.page), displayed=\(pdf2.displayedPageNumber()))")
        XCTAssertEqual(session2.page, 6)
        XCTAssertFalse(session2.continuous, "Reopened vault book must restore continuous mode")
        XCTAssertEqual(session2.sidebar, .tableOfContents, "Reopened vault book must restore sidebar mode")

        wc2.window?.close()
        doc2.close()
        try staged.hashGuard.verify()
    }

    private func buildTestEPUB(at destination: URL, entries: [(String, String)]) throws {
        let fm = FileManager.default
        let staging = destination.deletingLastPathComponent().appendingPathComponent("epub-src-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        for (relPath, content) in entries {
            let fileURL = staging.appendingPathComponent(relPath)
            try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: fileURL)
        }
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = staging
        zip.arguments = ["-q", "-X", "-r", destination.path] + entries.map(\.0)
        try zip.run()
        zip.waitUntilExit()
        XCTAssertEqual(zip.terminationStatus, 0, "zip must succeed creating test EPUB")
    }

    func testReopenEPUBRestoresChapterAndScrollPosition() throws {
        let env = AppEnvironment.current
        let caseDir = try AppTestHarness.scratchRoot()
            .appendingPathComponent("cases", isDirectory: true)
            .appendingPathComponent("reopen-epub-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: caseDir, withIntermediateDirectories: true)
        defer {
            AppTestHarness.closeAllOpenDocuments()
            try? FileManager.default.removeItem(at: caseDir)
        }

        let longBody = (1...80).map { "<p>Paragraph \($0) of chapter text to ensure the viewport scrolls well past one screen height.</p>" }.joined(separator: "\n")
        let epubURL = caseDir.appendingPathComponent("scrollable.epub")
        try buildTestEPUB(at: epubURL, entries: [
            ("mimetype", "application/epub+zip"),
            ("META-INF/container.xml", """
            <?xml version="1.0" encoding="UTF-8"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
            </container>
            """),
            ("OEBPS/content.opf", """
            <?xml version="1.0" encoding="UTF-8"?>
            <package xmlns="http://www.idpf.org/2007/opf" unique-identifier="uid" version="3.0">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:identifier id="uid">urn:uuid:reopen-epub-test</dc:identifier>
                <dc:title>Scrollable Test EPUB</dc:title>
                <dc:language>en</dc:language>
              </metadata>
              <manifest>
                <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
                <item id="ch2" href="ch2.xhtml" media-type="application/xhtml+xml"/>
              </manifest>
              <spine><itemref idref="ch1"/><itemref idref="ch2"/></spine>
            </package>
            """),
            ("OEBPS/ch1.xhtml", "<html><body><h1>Chapter One</h1>\(longBody)</body></html>"),
            ("OEBPS/ch2.xhtml", "<html><body><h1>Chapter Two</h1>\(longBody)</body></html>"),
        ])
        let hashGuard = try BookHashGuard.snapshot(books: [epubURL], root: caseDir)

        let seq1 = env.signals.latestSeq
        let (doc1, wc1) = try AppTestHarness.openDocument(at: epubURL, timeout: 20)
        XCTAssertNotNil(
            AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq1, documentPath: epubURL.path, timeout: 20)
        )
        let session1 = try XCTUnwrap(doc1.session)
        let web1 = try XCTUnwrap(wc1.webController)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) {
            web1.spineLoaded && web1.acceptSpineReports && !session1.viewRestorePending
        })

        var targetPixelY: Double = 0
        web1.webView?.evaluateJavaScript("""
        (function() {
          const el = document.querySelector('section[data-index="1"]');
          if (!el) return 0;
          const y = el.offsetTop + Math.round(el.offsetHeight * 0.45);
          window.scrollTo(0, y);
          return y;
        })();
        """) { result, _ in
            targetPixelY = (result as? NSNumber)?.doubleValue ?? 0
        }
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { targetPixelY > 200 })
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) {
            session1.page == 2 && (session1.package.state.scrollY ?? 0) > 0.2
        }, "Scrolling EPUB must update session chapter and scrollY (page=\(session1.page), scrollY=\(String(describing: session1.package.state.scrollY)))")
        let savedScroll = try XCTUnwrap(session1.package.state.scrollY)

        wc1.window?.close()
        doc1.close()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { NSDocumentController.shared.documents.isEmpty })

        let stateURL = epubURL.deletingPathExtension().appendingPathExtension("reader").appendingPathComponent("state.json")
        let savedState = try JSONDecoder().decode(ViewState.self, from: Data(contentsOf: stateURL))
        XCTAssertEqual(savedState.page, 2)
        XCTAssertEqual(savedState.scrollY ?? -1, savedScroll, accuracy: 0.05)

        let seq2 = env.signals.latestSeq
        let (doc2, wc2) = try AppTestHarness.openDocument(at: epubURL, timeout: 20)
        XCTAssertNotNil(
            AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq2, documentPath: epubURL.path, timeout: 20)
        )
        let session2 = try XCTUnwrap(doc2.session)
        let web2 = try XCTUnwrap(wc2.webController)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) {
            web2.spineLoaded && web2.acceptSpineReports && !session2.viewRestorePending
        })
        XCTAssertEqual(session2.page, 2, "Reopened EPUB must restore saved chapter")
        XCTAssertEqual(session2.package.state.scrollY ?? -1, savedScroll, accuracy: 0.1)

        var restoredY: Double = -1
        web2.webView?.evaluateJavaScript("window.scrollY") { result, _ in
            restoredY = (result as? NSNumber)?.doubleValue ?? 0
        }
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { restoredY >= 0 })
        XCTAssertEqual(restoredY, targetPixelY, accuracy: 80, "Reopened EPUB WKWebView must restore saved scrollY")

        wc2.window?.close()
        doc2.close()
        try hashGuard.verify()
    }

    func testReopenMarkdownRestoresSectionAndScrollPosition() throws {
        let env = AppEnvironment.current
        let caseDir = try AppTestHarness.scratchRoot()
            .appendingPathComponent("cases", isDirectory: true)
            .appendingPathComponent("reopen-md-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: caseDir, withIntermediateDirectories: true)
        defer {
            AppTestHarness.closeAllOpenDocuments()
            try? FileManager.default.removeItem(at: caseDir)
        }

        let filler = (1...60).map { "Paragraph \($0) with enough text to make this Markdown section taller than the reading viewport." }.joined(separator: "\n\n")
        let markdownText = "# Long Notes\n\n\(filler)\n\n## Second Section\n\n\(filler)\n"
        let mdURL = caseDir.appendingPathComponent("scrollable.md")
        try markdownText.write(to: mdURL, atomically: true, encoding: .utf8)
        let hashGuard = try BookHashGuard.snapshot(books: [mdURL], root: caseDir)

        let seq1 = env.signals.latestSeq
        let (doc1, wc1) = try AppTestHarness.openDocument(at: mdURL, timeout: 20)
        XCTAssertNotNil(
            AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq1, documentPath: mdURL.path, timeout: 20)
        )
        let session1 = try XCTUnwrap(doc1.session)
        let web1 = try XCTUnwrap(wc1.webController)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) {
            web1.spineLoaded && web1.acceptSpineReports && !session1.viewRestorePending
        })

        var targetPixelY: Double = 0
        web1.webView?.evaluateJavaScript("""
        (function() {
          const el = document.querySelector('section[data-tts-section="1"]');
          if (!el) return 0;
          const y = el.offsetTop + Math.round(el.offsetHeight * 0.4);
          window.scrollTo(0, y);
          return y;
        })();
        """) { result, _ in
            targetPixelY = (result as? NSNumber)?.doubleValue ?? 0
        }
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { targetPixelY > 200 })
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) {
            session1.page == 2 && (session1.package.state.scrollY ?? 0) > 0.15
        }, "Scrolling Markdown must update session section and scrollY (page=\(session1.page), scrollY=\(String(describing: session1.package.state.scrollY)))")
        let savedScroll = try XCTUnwrap(session1.package.state.scrollY)

        wc1.window?.close()
        doc1.close()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { NSDocumentController.shared.documents.isEmpty })

        let stateURL = mdURL.deletingPathExtension().appendingPathExtension("reader").appendingPathComponent("state.json")
        let savedState = try JSONDecoder().decode(ViewState.self, from: Data(contentsOf: stateURL))
        XCTAssertEqual(savedState.page, 2)
        XCTAssertEqual(savedState.scrollY ?? -1, savedScroll, accuracy: 0.05)

        let seq2 = env.signals.latestSeq
        let (doc2, wc2) = try AppTestHarness.openDocument(at: mdURL, timeout: 20)
        XCTAssertNotNil(
            AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq2, documentPath: mdURL.path, timeout: 20)
        )
        let session2 = try XCTUnwrap(doc2.session)
        let web2 = try XCTUnwrap(wc2.webController)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) {
            web2.spineLoaded && web2.acceptSpineReports && !session2.viewRestorePending
        })
        XCTAssertEqual(session2.page, 2, "Reopened Markdown must restore saved section")
        XCTAssertEqual(session2.package.state.scrollY ?? -1, savedScroll, accuracy: 0.1)

        var restoredY: Double = -1
        web2.webView?.evaluateJavaScript("window.scrollY") { result, _ in
            restoredY = (result as? NSNumber)?.doubleValue ?? 0
        }
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { restoredY >= 0 })
        XCTAssertEqual(restoredY, targetPixelY, accuracy: 80, "Reopened Markdown WKWebView must restore saved scrollY")

        wc2.window?.close()
        doc2.close()
        try hashGuard.verify()
    }

    // MARK: - Where Another Device Left Off

    func testBookOpensAtTheLineAnotherDeviceLeftOffAt() throws {
        let caseDir = try AppTestHarness.scratchRoot()
            .appendingPathComponent("cases", isDirectory: true)
            .appendingPathComponent("resume-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: caseDir, withIntermediateDirectories: true)
        defer {
            AppTestHarness.closeAllOpenDocuments()
            try? FileManager.default.removeItem(at: caseDir)
        }
        // Both chapters have the line, so the chapter has to count too.
        let lines = (1...80).map { "Paragraph \($0) of a chapter that is much taller than the window it is read in." }
        let markdown = caseDir.appendingPathComponent("resume.md")
        try "# One\n\n\(lines.joined(separator: "\n\n"))\n\n## Two\n\n\(lines.joined(separator: "\n\n"))\n".write(to: markdown, atomically: true, encoding: .utf8)
        let epub = caseDir.appendingPathComponent("resume.epub")
        let body = lines.map { "<p>\($0)</p>" }.joined(separator: "\n")
        try buildTestEPUB(at: epub, entries: [
            ("mimetype", "application/epub+zip"),
            ("META-INF/container.xml", """
            <?xml version="1.0" encoding="UTF-8"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles>
            </container>
            """),
            ("content.opf", """
            <?xml version="1.0" encoding="UTF-8"?>
            <package xmlns="http://www.idpf.org/2007/opf" unique-identifier="uid" version="3.0">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:identifier id="uid">urn:uuid:resume-epub-test</dc:identifier><dc:title>Resume</dc:title><dc:language>en</dc:language>
              </metadata>
              <manifest>
                <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
                <item id="ch2" href="ch2.xhtml" media-type="application/xhtml+xml"/>
              </manifest>
              <spine><itemref idref="ch1"/><itemref idref="ch2"/></spine>
            </package>
            """),
            ("ch1.xhtml", "<html><body><h1>One</h1>\(body)</body></html>"),
            ("ch2.xhtml", "<html><body><h1>Two</h1>\(body)</body></html>"),
        ])
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let pdf = caseDir.appendingPathComponent("resume.pdf")
        try FileManager.default.copyItem(at: paths.url(for: XCTUnwrap(manifest.book(id: "pdf-text-10p"))), to: pdf)
        let hashGuard = try BookHashGuard.snapshot(books: [markdown, epub, pdf], root: caseDir)

        for (book, page, line) in [(markdown, 2, lines[39]), (epub, 2, lines[39]), (pdf, 5, "From the jetty the harbor beacon blinked twice.")] {
            let document = try ReaderDocument(contentsOf: book, ofType: "public.data")
            let session = try XCTUnwrap(document.session)
            session.setOpeningPosition(ReadingPosition(page: page, quote: line, readsOn: true))
            session.openedFrom = "your phone"
            NSDocumentController.shared.addDocument(document)
            document.makeWindowControllers()
            document.showWindows()
            let window = try XCTUnwrap(document.windowControllers.first as? ReaderWindowController)
            XCTAssertTrue(AppTestHarness.waitUntil(timeout: 20) { session.toast == "Opened where you left off on your phone" }, book.lastPathComponent)
            XCTAssertEqual(session.page, page, book.lastPathComponent)
            XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { session.lineInView() == line }, "\(book.lastPathComponent) is at \(session.lineInView() ?? "no line")")
            if !session.isPDF {
                XCTAssertEqual(session.package.state.scrollY ?? 0, 0.5, accuracy: 0.05, book.lastPathComponent)
                // Back from the menu, with the keyboard in the book.
                let web = try XCTUnwrap(window.webController?.webView)
                let back = NSMenuItem(title: "Back", action: #selector(ReaderWindowController.goBack(_:)), keyEquivalent: "")
                XCTAssertFalse(web.validateUserInterfaceItem(back))
                session.recordJump(from: ReadingPosition(page: 1, scrollY: 0), to: window.currentReadingPosition)
                XCTAssertTrue(web.validateUserInterfaceItem(back))
                XCTAssertTrue(NSApp.sendAction(#selector(ReaderWindowController.goBack(_:)), to: web, from: back))
                XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { session.page == 1 }, book.lastPathComponent)
            }
            window.window?.close()
            document.close()
        }
        try hashGuard.verify()
    }
}
