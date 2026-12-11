import AppKit
import Foundation
import PDFKit
import ReaderCore
import ReaderTestSupport
import WebKit
import XCTest
@testable import Reader

/// Hosted integration tests proving trackpad pinch-to-zoom in and out works across
/// PDF, EPUB, and Markdown documents and persists to `state.json` without mutating book bytes.
final class PinchZoomTests: XCTestCase {
    private final class SyntheticMagnifyEvent: NSEvent {
        private let _magnification: CGFloat
        private let _phase: NSEvent.Phase
        private let _locationInWindow: NSPoint
        private let _windowNumber: Int

        init(magnification: CGFloat, phase: NSEvent.Phase, location: NSPoint, windowNumber: Int) {
            self._magnification = magnification
            self._phase = phase
            self._locationInWindow = location
            self._windowNumber = windowNumber
            super.init()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) not implemented") }

        override var type: NSEvent.EventType { .magnify }
        override var magnification: CGFloat { _magnification }
        override var phase: NSEvent.Phase { _phase }
        override var locationInWindow: NSPoint { _locationInWindow }
        override var windowNumber: Int { _windowNumber }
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

    private func sendPinch(to view: NSView, deltas: [CGFloat], window: NSWindow) {
        let center = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let winNum = window.windowNumber
        view.magnify(with: SyntheticMagnifyEvent(magnification: 0, phase: .began, location: center, windowNumber: winNum))
        for delta in deltas {
            view.magnify(with: SyntheticMagnifyEvent(magnification: delta, phase: .changed, location: center, windowNumber: winNum))
        }
        view.magnify(with: SyntheticMagnifyEvent(magnification: 0, phase: .ended, location: center, windowNumber: winNum))
    }

    private func evalString(_ webView: WKWebView, _ script: String) -> String? {
        var result: String?
        var done = false
        webView.evaluateJavaScript(script) { value, _ in
            result = value as? String
            done = true
        }
        _ = AppTestHarness.waitUntil(timeout: 5) { done }
        return result
    }

    func testPDFPinchToZoomInAndOutPersistsAndEscapesFitWidth() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.books(format: .pdf, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first)
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "pinch-pdf")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        let seq = AppEnvironment.current.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        let session = try XCTUnwrap(doc.session)
        let pdfVC = try XCTUnwrap(wc.pdfController)
        let window = try XCTUnwrap(wc.window)
        XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: staged.bookFileURL.path, timeout: 20))
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { pdfVC.didFinishOpeningLayout })

        let scroll = try XCTUnwrap(pdfVC.enclosingScrollClip(in: pdfVC.pdfView)?.enclosingScrollView)
        XCTAssertTrue(scroll.allowsMagnification)
        XCTAssertEqual(scroll.minMagnification, 0.1, accuracy: 0.01)
        XCTAssertEqual(scroll.maxMagnification, 8.0, accuracy: 0.01)

        let initialScale = Double(pdfVC.pdfView.scaleFactor)
        XCTAssertGreaterThan(initialScale, 0.1)

        // Pinch out (zoom in) directly on ReaderPDFView.
        sendPinch(to: pdfVC.pdfView, deltas: [0.15, 0.15], window: window)
        let zoomedIn = Double(pdfVC.pdfView.scaleFactor)
        XCTAssertGreaterThan(zoomedIn, initialScale * 1.15)
        XCTAssertFalse(pdfVC.pdfView.autoScales)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) {
            session.fitMode == .custom && abs(session.zoom - zoomedIn) < 0.01
        }, "Expected PDFViewScaleChanged to persist zoomed-in custom scale \(zoomedIn), got fit=\(session.fitMode) zoom=\(session.zoom)")

        // Enter Fit Width, then pinch in (zoom out) via NoteOverlay: must escape .fitWidth to .custom.
        pdfVC.fitWidth()
        XCTAssertEqual(session.fitMode, .fitWidth)
        let fitWidthScale = Double(pdfVC.pdfView.scaleFactor)
        sendPinch(to: pdfVC.overlay, deltas: [-0.25, -0.25], window: window)
        let zoomedOut = Double(pdfVC.pdfView.scaleFactor)
        XCTAssertLessThan(zoomedOut, fitWidthScale * 0.75)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) {
            session.fitMode == .custom && abs(session.zoom - zoomedOut) < 0.01
        }, "Expected PDFViewScaleChanged to escape fitWidth to custom scale \(zoomedOut), got fit=\(session.fitMode) zoom=\(session.zoom)")

        // Save and verify state.json on disk records the custom pinched zoom.
        try session.saveNow()
        let diskPackage = try SidecarPackage.read(from: session.directory, fs: AppEnvironment.current.fs)
        XCTAssertEqual(diskPackage.state.fitMode, FitMode.custom)
        XCTAssertEqual(diskPackage.state.zoom, zoomedOut, accuracy: 0.01)

        try staged.hashGuard.verify()
        AppTestHarness.closeDocument(doc, windowController: wc)
    }

    func testEPUBPinchToZoomInAndOutAndSmartMagnify() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.books(format: .epub, tier: .small, platform: .mac, opens: true).first)
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "pinch-epub")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        let seq = AppEnvironment.current.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        let session = try XCTUnwrap(doc.session)
        let webVC = try XCTUnwrap(wc.webController)
        let window = try XCTUnwrap(wc.window)
        XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: staged.bookFileURL.path, timeout: 20))
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { webVC.spineLoaded })
        let webView = try XCTUnwrap(webVC.webView)

        let initialScale = webVC.fontScale

        // Pinch out (zoom in).
        sendPinch(to: webView, deltas: [0.15, 0.2], window: window)
        let zoomedIn = webVC.fontScale
        XCTAssertGreaterThan(zoomedIn, initialScale * 1.25)
        XCTAssertEqual(session.zoom, zoomedIn, accuracy: 0.001)
        XCTAssertEqual(session.fitMode, .custom)
        let inFontSize = try XCTUnwrap(evalString(webView, "document.body.style.fontSize"))
        XCTAssertTrue(inFontSize.hasSuffix("px"))
        let inPx = try XCTUnwrap(Double(inFontSize.replacingOccurrences(of: "px", with: "")))
        XCTAssertEqual(inPx, 16 * zoomedIn, accuracy: 0.2)

        // Pinch in (zoom out below 100%).
        sendPinch(to: webView, deltas: [-0.35, -0.35], window: window)
        let zoomedOut = webVC.fontScale
        XCTAssertLessThan(zoomedOut, initialScale)
        XCTAssertGreaterThanOrEqual(zoomedOut, WebZoom.minScale)
        XCTAssertEqual(session.zoom, zoomedOut, accuracy: 0.001)
        let outFontSize = try XCTUnwrap(evalString(webView, "document.body.style.fontSize"))
        let outPx = try XCTUnwrap(Double(outFontSize.replacingOccurrences(of: "px", with: "")))
        XCTAssertEqual(outPx, 16 * zoomedOut, accuracy: 0.2)

        // Save and verify state.json on disk.
        try session.saveNow()
        let diskPackage = try SidecarPackage.read(from: session.directory, fs: AppEnvironment.current.fs)
        XCTAssertEqual(diskPackage.state.fitMode, FitMode.custom)
        XCTAssertEqual(diskPackage.state.zoom, zoomedOut, accuracy: 0.001)

        // Smart magnify (two-finger double-tap) resets back to 100%, then toggles to 125%.
        let center = webView.convert(NSPoint(x: webView.bounds.midX, y: webView.bounds.midY), to: nil)
        webView.smartMagnify(with: SyntheticMagnifyEvent(magnification: 0, phase: [], location: center, windowNumber: window.windowNumber))
        XCTAssertEqual(webVC.fontScale, WebZoom.defaultScale, accuracy: 0.001)
        webView.smartMagnify(with: SyntheticMagnifyEvent(magnification: 0, phase: [], location: center, windowNumber: window.windowNumber))
        XCTAssertEqual(webVC.fontScale, WebZoom.smartZoomScale, accuracy: 0.001)

        try staged.hashGuard.verify()
        AppTestHarness.closeDocument(doc, windowController: wc)
    }

    func testMarkdownPinchToZoomInAndOutUpdatesCSSVariableAndPersists() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.books(format: .markdown, tier: .small, platform: .mac, opens: true).first)
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "pinch-md")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        let seq = AppEnvironment.current.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        let session = try XCTUnwrap(doc.session)
        let webVC = try XCTUnwrap(wc.webController)
        let window = try XCTUnwrap(wc.window)
        XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: staged.bookFileURL.path, timeout: 20))
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { webVC.spineLoaded })
        let webView = try XCTUnwrap(webVC.webView)

        let initialScale = webVC.fontScale

        // Pinch out (zoom in).
        sendPinch(to: webView, deltas: [0.25], window: window)
        let zoomedIn = webVC.fontScale
        XCTAssertGreaterThan(zoomedIn, initialScale * 1.2)
        let cssVarIn = try XCTUnwrap(evalString(webView, "document.body.style.getPropertyValue('--font-scale')"))
        XCTAssertEqual(try XCTUnwrap(Double(cssVarIn)), zoomedIn, accuracy: 0.001)

        // Pinch in (zoom out below 100%).
        sendPinch(to: webView, deltas: [-0.55], window: window)
        let zoomedOut = webVC.fontScale
        XCTAssertLessThan(zoomedOut, initialScale)
        let cssVarOut = try XCTUnwrap(evalString(webView, "document.body.style.getPropertyValue('--font-scale')"))
        XCTAssertEqual(try XCTUnwrap(Double(cssVarOut)), zoomedOut, accuracy: 0.001)

        try session.saveNow()
        let diskPackage = try SidecarPackage.read(from: session.directory, fs: AppEnvironment.current.fs)
        XCTAssertEqual(diskPackage.state.fitMode, FitMode.custom)
        XCTAssertEqual(diskPackage.state.zoom, zoomedOut, accuracy: 0.001)

        try staged.hashGuard.verify()
        AppTestHarness.closeDocument(doc, windowController: wc)
    }
}
