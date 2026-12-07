import Foundation
import ReaderCore
import XCTest

/// Deterministic wall-clock sanity budgets replacing the standalone ReaderBench package.
/// Thresholds are intentionally generous for Debug/CI hosts while still catching O(n²) regressions.
final class PerformanceBudgetTests: XCTestCase {
    private static func makeHighlights(count: Int) -> HighlightsDocument {
        let fm = FrontMatter(
            kind: "highlights",
            version: 1,
            document: "BudgetBook.pdf",
            fingerprint: "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
            pdfID: "deadbeef"
        )
        let entries: [HighlightEntry] = (0..<count).map { i in
            let page = (i / 10) + 1
            return HighlightEntry(
                id: String(format: "h_%04d", i),
                color: (i % 6) + 1,
                page: page,
                quote: String(format: "Passage %04d on page %d of the handbook.", i, page),
                prefix: "preceding context ",
                suffix: " following context",
                section: "Chapter \((i / 100) + 1)",
                rects: [[72, 100, 480, 116]]
            )
        }
        return HighlightsDocument(frontMatter: fm, highlights: entries)
    }

    func test2000HighlightRenderAndParseBudget() {
        let doc = Self.makeHighlights(count: 2_000)

        let renderStart = Date()
        let rendered = doc.render()
        let renderElapsed = Date().timeIntervalSince(renderStart)

        let parseStart = Date()
        let parsed = HighlightsDocument.parse(rendered)
        let parseElapsed = Date().timeIntervalSince(parseStart)

        XCTAssertEqual(parsed.warnings, [])
        XCTAssertEqual(parsed.highlights.count, 2_000)
        XCTAssertLessThan(renderElapsed, 5.0, "2,000-highlight render regressed: \(renderElapsed)s")
        XCTAssertLessThan(parseElapsed, 5.0, "2,000-highlight parse regressed: \(parseElapsed)s")
    }

    func testReanchorAcross200PagesBudget() {
        let slices: [TextSlice] = (1...200).map { page in
            let body = (0..<10).map { offset in
                let i = (page - 1) * 10 + offset
                return String(format: "preceding context Passage %04d on page %d of the handbook. following context", i, page)
            }.joined(separator: " ")
            return TextSlice(page: page, section: "Chapter \((page - 1) / 10 + 1)", text: body)
        }
        let corpus = TextCorpus(slices: slices)
        var package = SidecarPackage.empty(
            identity: FrontMatter(kind: "notes", document: "BudgetBook.pdf", fingerprint: "sha256:0")
        )
        package.highlights = Self.makeHighlights(count: 200)
        // Scramble page hints to force full re-anchoring.
        for i in package.highlights.highlights.indices {
            package.highlights.highlights[i].page = 999
        }

        let start = Date()
        let report = Reanchorer.apply(package: &package, corpus: corpus)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertTrue(report.unresolvedIDs.isEmpty)
        XCTAssertEqual(package.highlights.highlights.first?.page, 1)
        XCTAssertEqual(package.highlights.highlights.last?.page, 20)
        XCTAssertLessThan(elapsed, 5.0, "200-highlight reanchor across 200 pages regressed: \(elapsed)s")
    }
}
