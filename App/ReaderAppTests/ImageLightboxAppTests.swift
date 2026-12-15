import AppKit
import CoreGraphics
import Foundation
import PDFKit
import ReaderCore
import ReaderTestSupport
import WebKit
import XCTest
@testable import Reader

/// Exercises click-to-enlarge and pinch-to-zoom across Markdown (raster PNG, SVG, broken image,
/// Mermaid diagram), EPUB (`epub-many-images`), and PDF (discrete figure vs full-page scan),
/// plus keyboard/menu routing, accessibility IDs, and clean deallocation.
final class ImageLightboxAppTests: XCTestCase {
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

    func testMarkdownRasterAndSVGImagesEnlargePinchZoomAndDeallocate() throws {
        let caseDir = try AppTestHarness.scratchRoot()
            .appendingPathComponent("cases/lightbox-md-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: caseDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: caseDir) }

        // Write a real 320x200 PNG and a 120x40 SVG next to the Markdown file.
        let pngURL = caseDir.appendingPathComponent("photo.png")
        try makePNGData(width: 320, height: 200).write(to: pngURL)
        let svgURL = caseDir.appendingPathComponent("diagram.svg")
        let svgContent = """
        <svg xmlns="http://www.w3.org/2000/svg" width="120" height="40" viewBox="0 0 120 40">
          <rect width="120" height="40" fill="#f4f1ea"/>
          <rect x="8" y="10" width="84" height="20" fill="#2d6a4f"/>
        </svg>
        """
        try svgContent.write(to: svgURL, atomically: true, encoding: .utf8)

        let mdURL = caseDir.appendingPathComponent("gallery.md")
        let md = """
        # Gallery

        ![Harbor photo](photo.png)

        ![Harbor chart](diagram.svg)

        ![Broken image](missing.png)
        """
        try md.write(to: mdURL, atomically: true, encoding: .utf8)

        let seq = AppEnvironment.current.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: mdURL, timeout: 20)
        defer { AppTestHarness.closeDocument(doc, windowController: wc) }
        XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: mdURL.path, timeout: 20))
        let webVC = try XCTUnwrap(wc.webController)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { webVC.spineLoaded })
        let webView = try XCTUnwrap(webVC.webView)

        // Wait for both valid images to load.
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) {
            let loaded = try? self.js("JSON.stringify([...document.querySelectorAll('img')].map(i => i.complete && i.naturalWidth > 0))", webView)
            return loaded == "[true,true,false]"
        }, "photo.png and diagram.svg should load while missing.png stays broken")

        // 1. Clicking broken image must NOT open the lightbox.
        _ = try js("document.querySelectorAll('img')[2].click(); 'ok'", webView)
        drainMainRunLoop(0.15)
        XCTAssertFalse(wc.isImageLightboxPresented, "broken image must not open lightbox")

        // 2. Clicking the raster PNG opens the lightbox, supports pinch/step/toggle/reset, and exposes IDs.
        _ = try js("document.querySelectorAll('img')[0].click(); 'ok'", webView)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { wc.isImageLightboxPresented })

        weak var weakRasterLightbox: ImageLightboxViewController?
        try autoreleasepool {
            let lightbox = try XCTUnwrap(wc.imageLightbox)
            weakRasterLightbox = lightbox
            XCTAssertEqual(lightbox.currentMagnification, 1.0, accuracy: 0.01)
            drainMainRunLoop(0.15)
            saveSnapshot("lightbox-raster-100.png", window: wc.window)

            // Verify accessibility IDs exist on the live lightbox view hierarchy.
            let ids = collectAccessibilityIDs(in: lightbox.view)
            XCTAssertTrue(ids.contains(AccessibilityID.imageLightbox.rawValue))
            XCTAssertTrue(ids.contains(AccessibilityID.imageLightboxClose.rawValue))
            XCTAssertTrue(ids.contains(AccessibilityID.imageLightboxZoomIn.rawValue))
            XCTAssertTrue(ids.contains(AccessibilityID.imageLightboxZoomOut.rawValue))
            XCTAssertTrue(ids.contains(AccessibilityID.imageLightboxZoomReset.rawValue))

            // Simulate trackpad pinch-out and pinch-in.
            lightbox.applyPinchDelta(0.8)
            XCTAssertEqual(lightbox.currentMagnification, 1.8, accuracy: 0.02)
            drainMainRunLoop(0.1)
            saveSnapshot("lightbox-raster-180.png", window: wc.window)
            lightbox.applyPinchDelta(-0.2)
            XCTAssertEqual(lightbox.currentMagnification, 1.44, accuracy: 0.02)

            // Toolbar / menu zoom actions route to the lightbox while open, not the background page font scale.
            let fontScaleBefore = webVC.fontScale
            wc.zoomIn(nil)
            XCTAssertGreaterThan(lightbox.currentMagnification, 1.44)
            XCTAssertEqual(webVC.fontScale, fontScaleBefore, accuracy: 0.001)
            wc.actualSize(nil)
            XCTAssertEqual(lightbox.currentMagnification, 1.0, accuracy: 0.02)

            // Double-click toggle zooms to 2.5x and back to 1.0x.
            lightbox.toggleZoom()
            XCTAssertEqual(lightbox.currentMagnification, ImageLightboxMath.doubleClickZoom, accuracy: 0.02)
            lightbox.toggleZoom()
            XCTAssertEqual(lightbox.currentMagnification, 1.0, accuracy: 0.02)

            // Escape closes the lightbox.
            let esc = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: wc.window?.windowNumber ?? 0, context: nil,
                characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53
            ))
            XCTAssertTrue(lightbox.handleKeyEvent(esc))
        }
        XCTAssertFalse(wc.isImageLightboxPresented)
        AppTestHarness.drainRunLoop(cycles: 2)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 3) { weakRasterLightbox == nil }, "dismissed raster lightbox must deallocate cleanly")

        // 3. Clicking the SVG image opens the vector lightbox and supports pinch-to-zoom.
        _ = try js("document.querySelectorAll('img')[1].click(); 'ok'", webView)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { wc.isImageLightboxPresented })

        weak var weakSVGLightbox: ImageLightboxViewController?
        try autoreleasepool {
            let lightbox = try XCTUnwrap(wc.imageLightbox)
            weakSVGLightbox = lightbox
            lightbox.applyPinchDelta(1.5)
            XCTAssertEqual(lightbox.currentMagnification, 2.5, accuracy: 0.02)
            lightbox.applyPinchDelta(10.0)
            XCTAssertEqual(lightbox.currentMagnification, ImageLightboxMath.maxMagnification, accuracy: 0.02)
            lightbox.resetZoom()
            XCTAssertEqual(lightbox.currentMagnification, 1.0, accuracy: 0.02)
            wc.dismissImageLightbox()
        }
        XCTAssertFalse(wc.isImageLightboxPresented)
        AppTestHarness.drainRunLoop(cycles: 2)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 3) { weakSVGLightbox == nil }, "dismissed SVG lightbox must deallocate cleanly")
    }

    func testEPUBImagesRenderAndEnlargeOnClick() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.book(id: "epub-many-images"))
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "lightbox-epub")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        let seq = AppEnvironment.current.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        defer { AppTestHarness.closeDocument(doc, windowController: wc) }
        XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: staged.bookFileURL.path, timeout: 20))
        let webVC = try XCTUnwrap(wc.webController)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { webVC.spineLoaded })
        let webView = try XCTUnwrap(webVC.webView)

        // EPUB chart images must load with real natural dimensions via reader-local://.
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) {
            (try? self.js("(() => { const img = document.querySelector('img'); return img && img.complete && img.naturalWidth > 0 ? 'loaded' : 'pending'; })()", webView)) == "loaded"
        }, "EPUB images should resolve and load in WKWebView")

        _ = try js("document.querySelector('img').click(); 'ok'", webView)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { wc.isImageLightboxPresented })
        let lightbox = try XCTUnwrap(wc.imageLightbox)
        drainMainRunLoop(0.3)
        saveSnapshot("lightbox-epub-svg-100.png", window: wc.window)
        lightbox.applyPinchDelta(1.0)
        XCTAssertEqual(lightbox.currentMagnification, 2.0, accuracy: 0.02)
        drainMainRunLoop(0.15)
        saveSnapshot("lightbox-epub-svg-200.png", window: wc.window)
        wc.dismissImageLightbox()
        XCTAssertFalse(wc.isImageLightboxPresented)
    }

    func testMermaidDiagramEnlargesOnClickWhileSourceToggleDoesNot() throws {
        let caseDir = try AppTestHarness.scratchRoot()
            .appendingPathComponent("cases/lightbox-mermaid-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: caseDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: caseDir) }

        let mdURL = caseDir.appendingPathComponent("diagram.md")
        let md = """
        # Architecture

        ```mermaid
        flowchart LR
          A[Reader] --> B[Lightbox]
        ```
        """
        try md.write(to: mdURL, atomically: true, encoding: .utf8)

        let seq = AppEnvironment.current.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: mdURL, timeout: 20)
        defer { AppTestHarness.closeDocument(doc, windowController: wc) }
        XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: mdURL.path, timeout: 20))
        let webVC = try XCTUnwrap(wc.webController)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { webVC.spineLoaded })
        let webView = try XCTUnwrap(webVC.webView)

        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 15) {
            (try? self.js("document.querySelector('figure.md-mermaid')?.dataset.mermaid || ''", webView)) == "rendered"
        }, "Mermaid diagram should render before clicking")

        // Clicking Source button must toggle source, not enlarge.
        _ = try js("document.querySelector('.md-mermaid-toggle').click(); 'ok'", webView)
        drainMainRunLoop(0.15)
        XCTAssertFalse(wc.isImageLightboxPresented, "clicking Source toggle must not open lightbox")

        // Clicking the rendered diagram opens the lightbox.
        _ = try js("document.querySelector('.md-mermaid-diagram').click(); 'ok'", webView)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { wc.isImageLightboxPresented })
        drainMainRunLoop(0.3)
        saveSnapshot("lightbox-mermaid-100.png", window: wc.window)
        wc.dismissImageLightbox()
        XCTAssertFalse(wc.isImageLightboxPresented)
    }

    func testPDFDiscreteFigureEnlargesWhileFullPageScanDoesNot() throws {
        let caseDir = try AppTestHarness.scratchRoot()
            .appendingPathComponent("cases/lightbox-pdf-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: caseDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: caseDir) }

        // 1. Discrete 240x160 figure on a 612x792 PDF page.
        let figurePDFURL = caseDir.appendingPathComponent("figure.pdf")
        let figureRect = CGRect(x: 120, y: 300, width: 240, height: 160)
        try makePDFWithImage(at: figureRect, pageSize: CGSize(width: 612, height: 792)).write(to: figurePDFURL)

        let seq = AppEnvironment.current.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: figurePDFURL, timeout: 20)
        defer { AppTestHarness.closeDocument(doc, windowController: wc) }
        XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: figurePDFURL.path, timeout: 20))
        let pdfVC = try XCTUnwrap(wc.pdfController)
        let page = try XCTUnwrap(pdfVC.pdfView.document?.page(at: 0))

        let detected = PDFImageHitDetector.imageRect(at: CGPoint(x: figureRect.midX, y: figureRect.midY), on: page)
        XCTAssertNotNil(detected, "discrete figure should be detected on PDF page")
        let viewPoint = pdfVC.pdfView.convert(CGPoint(x: figureRect.midX, y: figureRect.midY), from: page)
        XCTAssertTrue(pdfVC.openImageIfPresent(atViewPoint: viewPoint))
        XCTAssertTrue(wc.isImageLightboxPresented)
        let lightbox = try XCTUnwrap(wc.imageLightbox)
        lightbox.applyPinchDelta(0.5)
        XCTAssertEqual(lightbox.currentMagnification, 1.5, accuracy: 0.02)
        wc.dismissImageLightbox()

        // 2. Full-page scan PDF must NOT be treated as a clickable figure.
        let scanPDFURL = caseDir.appendingPathComponent("scan.pdf")
        try makePDFWithImage(at: CGRect(x: 0, y: 0, width: 612, height: 792), pageSize: CGSize(width: 612, height: 792)).write(to: scanPDFURL)
        let scanDoc = try XCTUnwrap(PDFDocument(url: scanPDFURL))
        let scanPage = try XCTUnwrap(scanDoc.page(at: 0))
        XCTAssertNil(PDFImageHitDetector.imageRect(at: CGPoint(x: 300, y: 400), on: scanPage), "full-page scan must not trigger lightbox")
    }

    // MARK: - Helpers

    private func js(_ expression: String, _ webView: WKWebView) throws -> String {
        var outcome: Result<String, Error>?
        webView.evaluateJavaScript(expression) { value, error in
            if let error {
                outcome = .failure(error)
            } else {
                outcome = .success(value.map { "\($0)" } ?? "")
            }
        }
        guard AppTestHarness.waitUntil(timeout: 5, condition: { outcome != nil }) else {
            throw NSError(domain: "ImageLightboxAppTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "JS timed out"])
        }
        return try outcome!.get()
    }

    private func saveSnapshot(_ name: String, window: NSWindow?) {
        guard let dir = ProcessInfo.processInfo.environment["READER_APPTEST_ARTIFACT_DIR"], !dir.isEmpty,
              let view = window?.contentView?.superview ?? window?.contentView else { return }
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0,
              let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        view.cacheDisplay(in: bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    private func drainMainRunLoop(_ seconds: TimeInterval) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
    }

    private func collectAccessibilityIDs(in view: NSView) -> Set<String> {
        var result = Set<String>()
        let id = view.accessibilityIdentifier()
        if !id.isEmpty { result.insert(id) }
        for child in view.subviews {
            result.formUnion(collectAccessibilityIDs(in: child))
        }
        return result
    }

    private func makePNGData(width: Int, height: Int) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(srgbRed: 0.16, green: 0.42, blue: 0.68, alpha: 1).setFill()
        NSBezierPath.fill(NSRect(x: 0, y: 0, width: width, height: height))
        NSColor(srgbRed: 0.96, green: 0.78, blue: 0.28, alpha: 1).setFill()
        NSBezierPath.fill(NSRect(x: 40, y: 40, width: width - 80, height: height - 80))
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private func makePDFWithImage(at imageRect: CGRect, pageSize: CGSize) throws -> Data {
        let pngData = try makePNGData(width: 240, height: 160)
        let image = try XCTUnwrap(NSImage(data: pngData)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else {
            throw NSError(domain: "ImageLightboxAppTests", code: 2)
        }
        var box = CGRect(origin: .zero, size: pageSize)
        guard let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            throw NSError(domain: "ImageLightboxAppTests", code: 3)
        }
        ctx.beginPDFPage(nil)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(box)
        ctx.draw(image, in: imageRect)
        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }
}
