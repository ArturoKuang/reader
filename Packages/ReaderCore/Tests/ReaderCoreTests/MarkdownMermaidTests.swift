import XCTest
@testable import ReaderCore
@testable import ReaderModels
@testable import ReaderFormats
@testable import ReaderStorage
@testable import ReaderAI
@testable import ReaderTTS
@testable import ReaderUpdater

final class MarkdownMermaidTests: XCTestCase {
    private func article(_ source: String) -> String {
        let model = MarkdownDocumentModel.parse(source: source, fileName: "/docs/Note.md")
        return MarkdownHTMLRenderer.renderArticleHTML(model, options: MarkdownRenderOptions(documentDirectory: "/docs"))
    }

    private func document(_ source: String) -> String {
        let model = MarkdownDocumentModel.parse(source: source, fileName: "/docs/Note.md")
        return MarkdownHTMLRenderer.renderDocumentHTML(model, options: MarkdownRenderOptions(documentDirectory: "/docs"), injectedScript: "")
    }

    /// The text a browser would give for the `<code>` element of the first diagram.
    private func diagramSource(in html: String) -> String? {
        guard let open = html.range(of: "<code class=\"language-mermaid\">"),
              let close = html.range(of: "</code>", range: open.upperBound..<html.endIndex) else { return nil }
        return String(html[open.upperBound..<close.lowerBound])
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    func testMermaidFenceBecomesExcludedDiagramFigureWithVerbatimSource() {
        let source = """
        flowchart LR
          subgraph Phone["Phone app"]
            A["Capture\\nhighlight"] --> B{Online?}
          end
          B -- yes --> C[(Sync server)]
        """
        let html = article("Intro\n\n```mermaid\n\(source)\n```\n\nAfter")
        XCTAssertTrue(html.contains(
            "<figure class=\"md-mermaid\" data-mermaid=\"pending\" data-tts-exclude=\"true\"><pre class=\"md-mermaid-source\">"
                + "<span class=\"md-code-lang\" data-tts-exclude=\"true\">mermaid</span><code class=\"language-mermaid\">"
        ), html)
        XCTAssertEqual(diagramSource(in: html), source)
        XCTAssertFalse(html.contains("tok-"), "diagram source is not syntax highlighted")
        XCTAssertTrue(html.contains("<p>Intro</p>") && html.contains("<p>After</p>"))
    }

    func testLanguageTagIsCaseInsensitiveAndIgnoresTrailingInfo() {
        for fence in ["mermaid", "MERMAID", "Mermaid", "mermaid title=\"Flow\""] {
            let html = article("```\(fence)\ngraph TD\n  A-->B\n```")
            XCTAssertTrue(html.contains("<figure class=\"md-mermaid\""), "\(fence): \(html)")
            XCTAssertEqual(diagramSource(in: html), "graph TD\n  A-->B", fence)
        }
        XCTAssertTrue(MarkdownHTMLRenderer.isMermaid(language: "MerMaid"))
        XCTAssertFalse(MarkdownHTMLRenderer.isMermaid(language: nil))
        XCTAssertFalse(MarkdownHTMLRenderer.isMermaid(language: "mermaidjs"))
    }

    func testSourceIsEscapedSoDiagramTextCannotInjectMarkup() {
        let hostile = "graph TD\n  A[\"<img src=x onerror=alert(1)>\"] --> B['</code></pre><script>alert(2)</script>']\n  B --> C[a & b]"
        let html = article("```mermaid\n\(hostile)\n```")
        XCTAssertFalse(html.contains("<script>"))
        XCTAssertFalse(html.contains("<img"))
        XCTAssertEqual(html.components(separatedBy: "</code>").count, 2, "the source cannot close its own code element")
        XCTAssertEqual(diagramSource(in: html), hostile)
    }

    func testOtherCodeBlocksAreUnchanged() {
        XCTAssertEqual(
            article("```swift\nlet mermaid = 1\n```").trimmingCharacters(in: .whitespacesAndNewlines),
            "<section data-tts-section=\"0\" data-anchor=\"md-preamble\">\n<pre><span class=\"md-code-lang\" data-tts-exclude=\"true\">swift</span><code>"
                + SyntaxHighlighter.highlight(code: "let mermaid = 1", language: "swift") + "</code></pre>\n</section>"
        )
        for source in ["```\ngraph TD\n```", "```mermaidjs\ngraph TD\n```", "```text\nmermaid\n```", "    graph TD\n    A-->B", "Inline `mermaid` code"] {
            XCTAssertFalse(article(source).contains("md-mermaid"), source)
        }
    }

    func testDiagramsNestedInListsAndQuotesStillRender() {
        let html = article("- item\n\n  ```mermaid\n  graph TD\n  ```\n\n> ```Mermaid\n> pie\n> ```")
        XCTAssertEqual(html.components(separatedBy: "<figure class=\"md-mermaid\"").count - 1, 2, html)
    }

    func testDocumentPolicyAllowsOnlyInlineAndBundledScripts() throws {
        let html = document("```mermaid\ngraph TD\n```")
        let policy = MarkdownHTMLRenderer.contentSecurityPolicy
        XCTAssertTrue(html.contains("<meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\">"))
        let directives = Dictionary(uniqueKeysWithValues: policy.split(separator: ";").compactMap { part -> (String, [String])? in
            let words = part.split(separator: " ").map(String.init)
            return words.first.map { ($0, Array(words.dropFirst())) }
        })
        XCTAssertEqual(directives["default-src"], ["'none'"])
        XCTAssertEqual(directives["script-src"], ["'unsafe-inline'", "reader-asset:"])
        XCTAssertNil(directives["connect-src"], "fetches fall back to default-src 'none'")
        for (name, sources) in directives {
            for source in sources {
                XCTAssertFalse(source.hasPrefix("http") || source == "*" || source == "'unsafe-eval'", "\(name) allows \(source)")
            }
        }
        let url = try XCTUnwrap(URL(string: MarkdownHTMLRenderer.mermaidScriptURL))
        XCTAssertEqual(url.scheme, MarkdownHTMLRenderer.bundledAssetScheme)
        XCTAssertEqual(url.host, "bundle")
        XCTAssertEqual(url.lastPathComponent, "mermaid.min.js")
        XCTAssertFalse(html.contains("<script src"), "the page loads Mermaid itself, and only when it finds a diagram")
    }

    func testStylesheetLaysOutWideAndPrintedDiagrams() {
        let css = MarkdownHTMLRenderer.stylesheet
        for rule in ["figure.md-mermaid {", "break-inside: avoid", ".md-mermaid-diagram {", "overflow-x: auto",
                     "figure.md-mermaid [hidden] { display: none !important; }", "@media print", ".md-mermaid-error::before"] {
            XCTAssertTrue(css.contains(rule), rule)
        }
    }
}
