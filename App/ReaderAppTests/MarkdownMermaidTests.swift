import AppKit
import CryptoKit
import Foundation
import ReaderCore
import WebKit
import XCTest
@testable import Reader

/// A real Markdown file with Mermaid fences, opened in the real window: diagrams draw as SVG from the
/// bundled script, bad syntax falls back to its source, and theme switches and live reloads redraw.
final class MarkdownMermaidTests: XCTestCase {
    private struct Figure: Decodable {
        let state: String?
        let ttsExcluded: Bool
        let svgNodes: Int
        let svgText: String
        let sourceHidden: Bool?
        let error: String?
        let marker: Bool
        let nodeFill: String?
        let labelInk: String?
        let themeFill: String
    }

    private static let flowchart = """
    flowchart LR
      subgraph Mac["Mac app"]
        A["Open book\\nPDF or EPUB"] --> B["Highlight\\nand note"]
      end
      subgraph Server["Sync server"]
        C[(Outbox)]
      end
      B -- push --> C
    """

    private static let document = """
    # Diagrams

    Opening paragraph about lighthouses.

    ```mermaid
    \(flowchart)
    ```

    Middle paragraph about the quiet harbor.

    ```Mermaid
    flowchart TD
      A -->
      this is not mermaid ((((
    ```

    Closing paragraph about zebrafish.
    """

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

    func testBundledMermaidMatchesItsPin() throws {
        for (name, asset) in BundledAssetSchemeHandler.assets {
            let url = try XCTUnwrap(BundledAssetSchemeHandler.fileURL(for: name), "\(name) is not in Reader.app")
            let digest = SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(digest, asset.sha256, name)
        }
    }

    func testMermaidRendersFallsBackFollowsThemesAndSurvivesLiveReload() throws {
        let caseDir = try AppTestHarness.scratchRoot()
            .appendingPathComponent("cases/markdown-mermaid-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: caseDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: caseDir) }
        let bookURL = caseDir.appendingPathComponent("diagrams.md")
        try Self.document.write(to: bookURL, atomically: true, encoding: .utf8)

        let seq = AppEnvironment.current.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: bookURL, timeout: 20)
        defer { AppTestHarness.closeDocument(doc, windowController: wc) }
        XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: bookURL.path, timeout: 20))
        let webVC = try XCTUnwrap(wc.webController)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { webVC.spineLoaded })
        let webView = try XCTUnwrap(webVC.webView)

        // 1. First load: one diagram drawn, one fallback.
        var figures = try waitForFigures(in: webView, timeout: 15) { $0.map(\.state) == ["rendered", "error"] }
        let drawn = figures[0]
        XCTAssertGreaterThan(drawn.svgNodes, 5, "the flowchart is an SVG with shapes")
        for label in ["Mac app", "Open book", "PDF or EPUB", "Sync server", "push"] {
            XCTAssertTrue(drawn.svgText.contains(label), "SVG lacks \(label): \(drawn.svgText)")
        }
        XCTAssertFalse(drawn.svgText.contains("\\n"), "\\n in a label is a line break, not text")
        XCTAssertEqual(drawn.sourceHidden, true)
        XCTAssertNil(drawn.error)
        let broken = figures[1]
        XCTAssertEqual(broken.svgNodes, 0)
        XCTAssertEqual(broken.sourceHidden, false, "bad syntax shows its source")
        XCTAssertFalse((broken.error ?? "").isEmpty, "bad syntax says why")
        XCTAssertTrue(figures.allSatisfy(\.ttsExcluded), "Read Aloud skips diagrams and their source")

        // Source shows the diagram's text, and hides it again.
        let toggle = "(() => { const f = document.querySelector('figure.md-mermaid'); f.querySelector('.md-mermaid-toggle').click(); return JSON.stringify([f.querySelector('.md-mermaid-source').hidden, f.querySelector('.md-mermaid-toggle').getAttribute('aria-pressed')]); })()"
        XCTAssertEqual(try js(toggle, webView), "[false,\"true\"]")
        XCTAssertEqual(try js(toggle, webView), "[true,\"false\"]")

        // Only the bundled script loaded, and Mermaid's scratch nodes are gone.
        let scripts = try js("JSON.stringify([...document.scripts].filter(s => s.src).map(s => s.src))", webView)
        XCTAssertEqual(scripts, "[\"\(MarkdownHTMLRenderer.mermaidScriptURL)\"]")
        XCTAssertEqual(try js("String(document.querySelectorAll('[id^=\"dReaderMermaid\"], body > [id^=\"ReaderMermaid\"]').length)", webView), "0")

        // 2. Find, selection, and highlights see the page text, not the diagram or its hidden source.
        XCTAssertEqual(try js("String(window.readerFind('Open book', true, true))", webView), "false")
        XCTAssertEqual(try js("String(window.readerFind('zebrafish', true, true))", webView), "true")
        XCTAssertEqual(try js("String(window.getSelection())", webView), "zebrafish")
        let captured = expectation(description: "selection captured")
        webVC.captureSelection { captured.fulfill() }
        wait(for: [captured], timeout: 5)
        XCTAssertEqual(webVC.session.selection?.text, "zebrafish")
        webVC.session.highlight(color: 2)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) {
            (try? self.js("document.querySelector('span[data-annotation-id]')?.textContent || ''", webView)) == "zebrafish"
        }, "the highlight after a diagram paints")

        // 3. Every theme redraws the diagram in its own colors with readable labels.
        for theme in ["Night", "Paper", "Quiet", "Original"] {
            wc.chooseTheme(NSMenuItem(title: theme, action: nil, keyEquivalent: ""))
            figures = try waitForFigures(in: webView, timeout: 10) { figures in
                guard let first = figures.first, first.state == "rendered", let fill = first.nodeFill else { return false }
                return Self.rgb(fill) == Self.rgb(first.themeFill)
            }
            let first = figures[0]
            let fill = try XCTUnwrap(first.nodeFill.flatMap(Self.rgb), theme)
            let ink = try XCTUnwrap(first.labelInk.flatMap(Self.rgb), theme)
            XCTAssertGreaterThanOrEqual(Self.contrast(fill, ink), 4.5, "\(theme): label \(ink) on node \(fill)")
            XCTAssertEqual(figures[1].state, "error", theme)
        }

        // 4. Live reload keeps the unchanged diagram's drawing and draws the new one.
        _ = try js("document.querySelector('.md-mermaid-diagram').__readerTestMarker = true; 'ok'", webView)
        let added = Self.document + "\n\n```mermaid\nsequenceDiagram\n  Reader->>Server: PUT highlights\n  Server-->>Reader: 200 rev 42\n```\n"
        try added.write(to: bookURL, atomically: true, encoding: .utf8)
        figures = try waitForFigures(in: webView, timeout: 10) { $0.map(\.state) == ["rendered", "error", "rendered"] }
        XCTAssertTrue(figures[0].marker, "the unchanged diagram kept its drawing")
        XCTAssertTrue(figures[2].svgText.contains("PUT highlights"), figures[2].svgText)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) {
            (try? self.js("document.querySelector('span[data-annotation-id]')?.textContent || ''", webView)) == "zebrafish"
        }, "the highlight repaints after reload")
    }

    // MARK: - Helpers

    private func js(_ script: String, _ webView: WKWebView) throws -> String {
        try AppTestHarness.evaluateJS(script, in: webView) as? String ?? ""
    }

    private static let probe = """
    JSON.stringify([...document.querySelectorAll('#reader-md-article figure.md-mermaid')].map(figure => {
      const host = figure.querySelector(':scope > .md-mermaid-diagram');
      const svg = host && host.shadowRoot && host.shadowRoot.querySelector('svg');
      const source = figure.querySelector(':scope > .md-mermaid-source');
      const notice = figure.querySelector(':scope > .md-mermaid-error');
      const shape = svg && svg.querySelector('.node rect, .node polygon, .node path');
      const label = svg && svg.querySelector('.node .nodeLabel, .node text');
      return {
        state: figure.dataset.mermaid || null,
        ttsExcluded: figure.dataset.ttsExclude === 'true',
        svgNodes: svg ? svg.querySelectorAll('*').length : 0,
        svgText: svg ? svg.textContent : '',
        sourceHidden: source ? source.hidden : null,
        error: notice ? notice.dataset.message || '' : null,
        marker: !!(host && host.__readerTestMarker),
        nodeFill: shape ? getComputedStyle(shape).fill : null,
        labelInk: label ? (label.localName === 'text' ? getComputedStyle(label).fill : getComputedStyle(label).color) : null,
        themeFill: getComputedStyle(document.body).getPropertyValue('--surface-elev').trim()
      };
    }))
    """

    private func waitForFigures(in webView: WKWebView, timeout: TimeInterval, until done: ([Figure]) -> Bool) throws -> [Figure] {
        var latest: [Figure] = []
        let ok = AppTestHarness.waitUntil(timeout: timeout) {
            guard let raw = try? self.js(Self.probe, webView),
                  let figures = try? JSONDecoder().decode([Figure].self, from: Data(raw.utf8)) else { return false }
            latest = figures
            return done(figures)
        }
        if !ok { XCTFail("diagrams did not settle: \(latest.map { ($0.state ?? "nil", $0.nodeFill ?? "nil", $0.themeFill, $0.error ?? "") })") }
        return latest
    }

    /// `#rrggbb` or `rgb(r, g, b)` as 0–255 components.
    private static func rgb(_ css: String) -> [Double]? {
        let value = css.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("#"), value.count == 7, let number = Int(value.dropFirst(), radix: 16) {
            return [Double(number >> 16 & 255), Double(number >> 8 & 255), Double(number & 255)]
        }
        let parts = value.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }.split(separator: ",").compactMap {
            Double($0.trimmingCharacters(in: .whitespaces))
        }
        return parts.count >= 3 ? Array(parts.prefix(3)) : nil
    }

    /// WCAG contrast ratio.
    private static func contrast(_ a: [Double], _ b: [Double]) -> Double {
        func luminance(_ c: [Double]) -> Double {
            let l = c.map { v -> Double in
                let s = v / 255
                return s <= 0.03928 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2]
        }
        let (hi, lo) = (max(luminance(a), luminance(b)), min(luminance(a), luminance(b)))
        return (hi + 0.05) / (lo + 0.05)
    }
}
