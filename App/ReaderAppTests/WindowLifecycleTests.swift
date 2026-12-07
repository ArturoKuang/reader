import AppKit
import Foundation
import ReaderCore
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
        XCTAssertNotNil(session.onVaultHoldOwnWrite, "vault session must wire onVaultHoldOwnWrite for tutor logs")

        let index = LibraryIndex.load(from: AppEnvironment.current.paths.indexFile, fs: AppEnvironment.current.fs)
        let entry = try XCTUnwrap(index.documents.first { $0.bookPath == staged.bookFileURL.path })
        XCTAssertEqual(entry.pdfID, expectedPDFID)

        doc.close()
        try staged.hashGuard.verify()
    }
}
