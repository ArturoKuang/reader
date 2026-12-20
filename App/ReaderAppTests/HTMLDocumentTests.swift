import ReaderCore
import WebKit
import XCTest
@testable import Reader

final class HTMLDocumentTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        AppTestHarness.closeAllOpenDocuments()
        AppTestHarness.resetIsolatedAppState()
        directory = try AppTestHarness.scratchRoot().appendingPathComponent("cases/html-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        AppTestHarness.closeAllOpenDocuments()
        AppTestHarness.resetIsolatedAppState()
        try FileManager.default.removeItem(at: directory)
        try super.tearDownWithError()
    }

    func testOpenStaticHTMLAndSaveHighlight() throws {
        let book = directory.appendingPathComponent("essay.html")
        let source = """
        <!doctype html><html><head><title>Sea &amp; Sky</title>
        <link rel="stylesheet" href="local.css">
        <script>document.body.textContent = 'unexpected'</script>
        <meta http-equiv="refresh" content="0;url=other.html">
        </head><body><main>
        <h1>First <em>light</em></h1><p>Sunrise <span hidden>invisible</span> today.</p>
        <a href="#Sea">Next</a>
        <section><h2 id="Sea">Waves</h2><p>Blue <strong>water</strong> in the bay.</p>
        <img src="sun.svg" onload="this.remove()"></section></main></body></html>
        """
        try source.write(to: book, atomically: true, encoding: .utf8)
        try "strong { color: rgb(12, 34, 56); }".write(to: directory.appendingPathComponent("local.css"), atomically: true, encoding: .utf8)
        try #"<svg xmlns="http://www.w3.org/2000/svg" width="32" height="32"></svg>"#
            .write(to: directory.appendingPathComponent("sun.svg"), atomically: true, encoding: .utf8)

        let (doc, wc) = try AppTestHarness.openDocument(at: book)
        let vc = try XCTUnwrap(wc.webController)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { vc.spineLoaded })
        let web = try XCTUnwrap(vc.webView)
        let session = vc.session
        XCTAssertEqual(session.bookKind, .html)
        XCTAssertFalse(session.supportsSync)
        XCTAssertEqual(session.bookText?.title, "Sea & Sky")
        XCTAssertEqual(session.outline.map(\.title), ["First light", "Waves"])
        XCTAssertEqual(session.outline.map(\.depth), [0, 1])
        XCTAssertEqual(session.pageCount, 2)
        XCTAssertEqual(session.webSectionTitles, ["First light", "Waves"])
        XCTAssertFalse(try XCTUnwrap(session.bookText?.pages.first).text.contains("invisible"))
        XCTAssertFalse(web.configuration.defaultWebpagePreferences.allowsContentJavaScript)
        func js(_ script: String) throws -> String {
            try AppTestHarness.evaluateJS("String(\(script))", in: web) as? String ?? ""
        }
        XCTAssertEqual(try js("document.querySelectorAll('script,meta[http-equiv=refresh],[onload]').length"), "0")
        XCTAssertEqual(try js("document.querySelector('img').naturalWidth"), "32")
        XCTAssertEqual(try js("getComputedStyle(document.querySelector('strong')).color"), "rgb(12, 34, 56)")
        XCTAssertEqual(try js("document.getElementById('Sea').innerText"), "Waves")
        XCTAssertEqual(try js("window.readerTTSExtractSections([])[1].text.includes('in the bay')"), "true")
        XCTAssertEqual(try js("window.readerFind('water', true, true)"), "true")
        let captured = expectation(description: "selection")
        vc.captureSelection { captured.fulfill() }
        wait(for: [captured], timeout: 5)
        XCTAssertEqual(session.selection?.text, "water")
        XCTAssertEqual(session.selection?.cfi.flatMap { MarkdownAnchor(value: $0) }?.sectionIndex, 1)
        session.highlight(color: 2)
        doc.save(nil)
        let sidecar = directory.appendingPathComponent("essay.reader")
        let saved = try String(contentsOf: sidecar.appendingPathComponent("highlights.md"), encoding: .utf8)
        XCTAssertTrue(saved.contains("water"))
        XCTAssertTrue(saved.contains("mdloc(s=1,a=reader-html-1"))
        XCTAssertEqual(try Data(contentsOf: book), Data(source.utf8))
        AppTestHarness.closeDocument(doc, windowController: wc)

        let (_, reopened) = try AppTestHarness.openDocument(at: sidecar)
        let second = try XCTUnwrap(reopened.webController)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { second.spineLoaded })
        XCTAssertEqual(second.session.bookKind, .html)
        let painted = try AppTestHarness.evaluateJS("document.querySelector('span[data-annotation-id]')?.textContent", in: XCTUnwrap(second.webView))
        XCTAssertEqual(painted as? String, "water")
    }

    func testHTMFragmentWithoutHeadings() throws {
        let book = directory.appendingPathComponent("Fragment.htm")
        try "<p>Snow &amp; ice ❄️".write(to: book, atomically: true, encoding: .utf8)
        let (_, wc) = try AppTestHarness.openDocument(at: book)
        let vc = try XCTUnwrap(wc.webController)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { vc.spineLoaded })
        XCTAssertEqual(vc.session.pageCount, 1)
        XCTAssertEqual(vc.session.sectionTitle, "Fragment")
        XCTAssertEqual(vc.session.bookText?.pages.first?.text, "Snow & ice ❄️")
    }
}
