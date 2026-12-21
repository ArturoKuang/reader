import AppKit
import Combine
import Foundation
import ReaderCore
import WebKit
import XCTest
@testable import Reader

final class MarkdownScrollAndHighlightTests: XCTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        AppTestHarness.resetIsolatedAppState()
    }

    override func tearDownWithError() throws {
        AppTestHarness.closeAllOpenDocuments()
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    private func makeCaseDir(_ name: String) throws -> URL {
        let dir = try AppTestHarness.scratchRoot()
            .appendingPathComponent("cases", isDirectory: true)
            .appendingPathComponent("\(name)-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func eval<T>(_ webView: WKWebView?, _ script: String, as type: T.Type = T.self) -> T? {
        guard let webView else { return nil }
        var output: T?
        var done = false
        webView.evaluateJavaScript(script) { value, _ in
            output = value as? T
            done = true
        }
        _ = AppTestHarness.waitUntil(timeout: 5) { done }
        return output
    }

    private func evalDict(_ webView: WKWebView?, _ script: String) -> [String: Any]? {
        eval(webView, script, as: [String: Any].self)
    }

    private func evalDouble(_ webView: WKWebView?, _ script: String) -> Double? {
        guard let webView else { return nil }
        var output: Double?
        var done = false
        webView.evaluateJavaScript(script) { value, _ in
            if let num = value as? NSNumber {
                output = num.doubleValue
            }
            done = true
        }
        _ = AppTestHarness.waitUntil(timeout: 5) { done }
        return output
    }

    private func openMarkdown(
        named fileName: String,
        content: String,
        highlights: [HighlightEntry] = [],
        in caseDir: URL
    ) throws -> (ReaderDocument, ReaderWindowController, ReaderSession, WebDocumentContainerViewController) {
        let mdURL = caseDir.appendingPathComponent(fileName)
        try content.write(to: mdURL, atomically: true, encoding: .utf8)

        let env = AppEnvironment.current
        let seq = env.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: mdURL, timeout: 20)
        XCTAssertNotNil(
            AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: mdURL.path, timeout: 20)
        )
        let session = try XCTUnwrap(doc.session)
        let web = try XCTUnwrap(wc.webController)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) {
            web.spineLoaded && web.acceptSpineReports && !session.viewRestorePending
        })

        if !highlights.isEmpty {
            let paintSeq = env.signals.latestSeq
            session.editAnnotations("Seed Highlights") {
                session.package.highlights.highlights = highlights
            }
            XCTAssertNotNil(
                AppTestHarness.waitForSignal(ReaderSignals.annotationsPainted, since: paintSeq, documentPath: mdURL.path, timeout: 5)
            )
        }

        return (doc, wc, session, web)
    }

    func testChapterNoteLeavesSourceAndSpeechTextIntactAndMovesFollowingProse() throws {
        let caseDir = try makeCaseDir("note-opening")
        defer { try? FileManager.default.removeItem(at: caseDir) }
        let quote = "With each throw it lands a little farther away."
        let paragraph = "Imagine throwing a stone from the top of a mountain. " + quote
        let content = "*Chapter IV*\n\n# Falling sideways\n\n" + paragraph + "\n\nThe Moon is falling too."
        let (_, _, _, controller) = try openMarkdown(named: "Chapter.md", content: content, in: caseDir)
        let web = try XCTUnwrap(controller.webView)
        let selection: [String]? = eval(web, """
            (() => {
                const p = document.querySelector('h1.reader-opening + p');
                const initial = p.querySelector('.reader-initial');
                document.body.dataset.theme = 'night';
                const ink = getComputedStyle(initial).color;
                const text = p.lastChild;
                const selection = document.getSelection();
                selection.setBaseAndExtent(text, text.data.indexOf("With each"), text, text.data.length);
                const result = [window.readerSelection().text, p.textContent, ink];
                selection.setBaseAndExtent(initial.firstChild, 0, text, 6);
                result.push(window.readerSelection().text);
                selection.removeAllRanges();
                window.readerPaint([{id:'test', quote:'\(quote)', color:2}]);
                window.readerTrackNote('test');
                return result;
            })()
            """)
        XCTAssertEqual(selection, [quote, paragraph, "rgb(245, 166, 141)", "Imagine"])
        let values: [String]? = eval(web, """
            (() => {
                const p = document.querySelector('h1.reader-opening + p');
                const next = p.nextElementSibling;
                const before = next.offsetTop;
                window.readerNoteAnchor('test', false);
                window.readerNoteSpace('test', 160);
                const after = next.offsetTop;
                window.readerNoteSpace('stale', 240);
                const unchanged = next.offsetTop;
                const end = p.getBoundingClientRect().bottom + window.scrollY;
                const [y, gap] = window.readerNoteOffset(end, p.parentElement);
                window.readerTrackNote(null);
                return [p.textContent, String(after - before), String(unchanged - after),
                        String(gap), String(Math.round(end - y)), String(next.offsetTop - before)];
            })()
            """)
        XCTAssertEqual(values, [paragraph, "160", "0", "160", "160", "0"])
    }

    // MARK: - 1. Scroll Performance & Zero Redundant SwiftUI / IPC Storm

    func testMarkdownScrollingWithinSectionAvoidsRedundantSessionPublishesAndIPCStorm() throws {
        let caseDir = try makeCaseDir("md-scroll-perf")
        defer { try? FileManager.default.removeItem(at: caseDir) }

        var sections: [String] = []
        for s in 1...10 {
            let body = (1...35).map { p in
                "Section \(s) paragraph \(p): Quantum physics describes fungible particles in a continuous multiverse with enough prose to create realistic vertical reading height."
            }.joined(separator: "\n\n")
            sections.append("## Section \(s)\n\n\(body)")
        }
        let markdown = "# Long Book Chapter\n\nIntro paragraph.\n\n" + sections.joined(separator: "\n\n")

        let (doc, wc, session, web) = try openMarkdown(named: "long-chapter.md", content: markdown, in: caseDir)
        defer {
            wc.window?.close()
            doc.close()
        }

        // Open Notes inspector just like the user's reading layout.
        session.show(tab: .notes, forceOpen: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        // Scroll into Section 1 and settle so initial state is cleanly inside Section 1.
        let sec1Start = try XCTUnwrap(evalDouble(web.webView, """
        (function() {
          const el = document.querySelector('section[data-tts-section="1"]');
          if (!el) return -1;
          window.scrollTo(0, el.offsetTop + 60);
          return el.offsetTop + 60;
        })();
        """))
        XCTAssertGreaterThan(sec1Start, 0)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 3) { session.page == 2 })
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))

        // Instrument JS bridge message counts and SwiftUI objectWillChange emissions.
        _ = eval(web.webView, """
        (function() {
          window.__testCounts = { spine: 0, scroll: 0, total: 0 };
          const handler = window.webkit.messageHandlers.reader;
          if (!handler.__origPost) {
            handler.__origPost = handler.postMessage.bind(handler);
            handler.postMessage = function(msg) {
              if (msg && msg.kind === 'spine') window.__testCounts.spine++;
              if (msg && msg.kind === 'scroll') window.__testCounts.scroll++;
              window.__testCounts.total++;
              return handler.__origPost(msg);
            };
          }
          return true;
        })();
        """, as: Bool.self)

        var objectWillChangeCount = 0
        let cancellable = session.objectWillChange.sink { _ in
            objectWillChangeCount += 1
        }
        defer { cancellable.cancel() }

        // Simulate 25 rapid trackpad scroll frames within Section 1 (all staying in Section 1).
        for step in 1...25 {
            let y = sec1Start + Double(step) * 35.0
            web.webView?.evaluateJavaScript("window.scrollTo(0, \(y));")
            RunLoop.main.run(until: Date().addingTimeInterval(0.016))
        }
        // Let trailing scroll report settle.
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))

        let spineCount = Int(evalDouble(web.webView, "window.__testCounts.spine") ?? -1)
        let scrollCount = Int(evalDouble(web.webView, "window.__testCounts.scroll") ?? -1)

        XCTAssertEqual(
            objectWillChangeCount, 0,
            "Scrolling within the same Markdown section must not trigger SwiftUI objectWillChange rebuilds (got \(objectWillChangeCount))"
        )
        XCTAssertEqual(
            spineCount, 0,
            "Scrolling within the same Markdown section must not spam spine IPC messages (got \(spineCount))"
        )
        XCTAssertLessThanOrEqual(
            scrollCount, 8,
            "Continuous scrolling must throttle scroll IPC instead of posting on every frame (got \(scrollCount))"
        )
        XCTAssertGreaterThan(
            session.package.state.scrollY ?? 0, 0.1,
            "Final scrollY must still be recorded after scrolling settles"
        )

        // Crossing into Section 2 must still update section title and page once.
        let sec2Start = try XCTUnwrap(evalDouble(web.webView, """
        (function() {
          const el = document.querySelector('section[data-tts-section="2"]');
          if (!el) return -1;
          window.scrollTo(0, el.offsetTop + 120);
          return el.offsetTop + 120;
        })();
        """))
        XCTAssertGreaterThan(sec2Start, sec1Start)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 3) {
            session.page == 3 && session.sectionTitle == "Section 2"
        }, "Crossing into Section 2 must update page and sectionTitle (page=\(session.page), title=\(session.sectionTitle))")
    }

    // MARK: - 2. Clicking Highlight in Inspector Must Not Jump to Section Top / Flash Blank

    func testMarkdownClickingHighlightInInspectorNeverJumpsToSectionTop() throws {
        let caseDir = try makeCaseDir("md-hl-click-steady")
        defer { try? FileManager.default.removeItem(at: caseDir) }

        let beforeParagraphs = (1...55).map { i in
            "Opening analysis paragraph \(i) explaining parallel universes, deterministic laws, and symmetry before reaching the highlighted passages."
        }.joined(separator: "\n\n")

        let quote1 = "mere exact copies obeying deterministic, symmetrical laws can never become different, yet fungible objects can."
        let quote2 = "Everyday language trips over this diversity within fungibility: every dollar shares literally all attributes with every other dollar."

        let afterParagraphs = (1...30).map { i in
            "Closing paragraph \(i) elaborating on diversity within fungibility across the multiverse."
        }.joined(separator: "\n\n")

        let sectionHeading = "Two Identical Universes, Fungibility, and Diversity Within Fungibility"
        let markdown = """
        # Multiverse Notes

        ## \(sectionHeading)

        \(beforeParagraphs)

        That is the first weird property of fungibility: \(quote1)

        Here is the second weird property. \(quote2) Saying they have no owner is misleading.

        \(afterParagraphs)
        """

        let anchorID = "two-identical-universes-fungibility-and-diversity-within-fungibility"
        let cfi1 = MarkdownAnchor.make(sectionIndex: 1, anchorID: anchorID, start: 4000, end: 4100).rawValue
        let cfi2 = MarkdownAnchor.make(sectionIndex: 1, anchorID: anchorID, start: 4200, end: 4320).rawValue

        let h1 = HighlightEntry(
            id: "h_first",
            color: 1,
            cfi: cfi1,
            quote: quote1,
            prefix: "first weird property of fungibility: ",
            suffix: "",
            section: sectionHeading
        )
        let h2 = HighlightEntry(
            id: "h_second",
            color: 1,
            cfi: cfi2,
            quote: quote2,
            prefix: "Here is the second weird property. ",
            suffix: " Saying they have no owner",
            section: sectionHeading
        )

        let (doc, wc, session, web) = try openMarkdown(
            named: "fungibility.md",
            content: markdown,
            highlights: [h1, h2],
            in: caseDir
        )
        defer {
            wc.window?.close()
            doc.close()
        }

        // Scroll directly so both highlights are visible in the viewport (matching the user's video).
        let setup = evalDict(web.webView, """
        (function() {
          const span1 = document.querySelector('span[data-annotation-id="h_first"]');
          const span2 = document.querySelector('span[data-annotation-id="h_second"]');
          const heading = document.getElementById('\(anchorID)');
          if (!span1 || !span2 || !heading) return null;
          span1.scrollIntoView({ block: 'center', behavior: 'instant' });
          return {
            scrollY: window.scrollY,
            headingTop: heading.offsetTop,
            span1Y: span1.getBoundingClientRect().top + window.scrollY,
            span2Y: span2.getBoundingClientRect().top + window.scrollY
          };
        })();
        """)

        let startScrollY = try XCTUnwrap((setup?["scrollY"] as? NSNumber)?.doubleValue)
        let headingTop = try XCTUnwrap((setup?["headingTop"] as? NSNumber)?.doubleValue)
        XCTAssertGreaterThan(startScrollY - headingTop, 1000, "Fixture must place highlights far below the section heading")

        // Record every window.scrollY sampled via scroll events and rAF while clicking highlights.
        _ = eval(web.webView, """
        (function() {
          window.__scrollSamples = [window.scrollY];
          window.__sampling = true;
          window.addEventListener('scroll', () => {
            if (window.__sampling) window.__scrollSamples.push(window.scrollY);
          }, { passive: true });
          const tick = () => {
            if (!window.__sampling) return;
            window.__scrollSamples.push(window.scrollY);
            requestAnimationFrame(tick);
          };
          requestAnimationFrame(tick);
          return true;
        })();
        """, as: Bool.self)

        // Click Highlight 2, then Highlight 1 — mirroring RightPanelView.jumpAnnotation.
        wc.reveal(Annotation(highlight: h2).readingPosition)
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))

        wc.reveal(Annotation(highlight: h1).readingPosition)
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))

        let result = evalDict(web.webView, """
        (function() {
          window.__sampling = false;
          const samples = window.__scrollSamples || [];
          const span1 = document.querySelector('span[data-annotation-id="h_first"]');
          const rect1 = span1 ? span1.getBoundingClientRect() : null;
          const nestedFlash = document.querySelectorAll('span[data-annotation-id] .reader-flash').length;
          return {
            minY: Math.min(...samples),
            maxY: Math.max(...samples),
            finalY: window.scrollY,
            inView: !!(rect1 && rect1.top >= 0 && rect1.bottom <= window.innerHeight),
            nestedFlash
          };
        })();
        """)

        let minY = try XCTUnwrap((result?["minY"] as? NSNumber)?.doubleValue)
        let inView = (result?["inView"] as? Bool) ?? false
        let nestedFlash = (result?["nestedFlash"] as? NSNumber)?.intValue ?? -1

        XCTAssertGreaterThan(
            minY, headingTop + 500,
            "Clicking a highlight in Markdown must NEVER yank scrollY up toward the section heading (headingTop=\(headingTop), minY=\(minY), startScrollY=\(startScrollY))"
        )
        XCTAssertTrue(inView, "Clicked highlight must remain visible in viewport")
        XCTAssertEqual(nestedFlash, 0, "Flashing an already-painted highlight must not inject/split DOM .reader-flash spans inside it")
        XCTAssertGreaterThan(
            session.package.state.scrollY ?? 0, 0.2,
            "Revealing a highlight halfway down a section must not clobber saved scrollY to 0"
        )
    }

    // MARK: - 3. Clicking Offscreen Repeated Quote Lands on the Exact Highlight

    func testMarkdownClickingOffscreenRepeatedHighlightLandsOnExactOccurrence() throws {
        let caseDir = try makeCaseDir("md-hl-repeated")
        defer { try? FileManager.default.removeItem(at: caseDir) }

        let repeated = "fungibility is subtle"
        let filler = (1...50).map { i in
            "Intermediate paragraph \(i) separating the first mention from the highlighted second mention far below."
        }.joined(separator: "\n\n")

        let markdown = """
        # Repeated Quotes

        ## Main Section

        First casual mention: \(repeated) in early context.

        \(filler)

        Target highlighted passage: \(repeated) in the concluding argument.
        """

        let cfi = MarkdownAnchor.make(sectionIndex: 1, anchorID: "main-section", start: 3500, end: 3521).rawValue
        let hTarget = HighlightEntry(
            id: "h_target",
            color: 2,
            cfi: cfi,
            quote: repeated,
            prefix: "Target highlighted passage: ",
            suffix: " in the concluding argument.",
            section: "Main Section"
        )

        let (doc, wc, session, web) = try openMarkdown(
            named: "repeated.md",
            content: markdown,
            highlights: [hTarget],
            in: caseDir
        )
        defer {
            wc.window?.close()
            doc.close()
        }

        // Start at top of document.
        _ = evalDouble(web.webView, "(window.scrollTo(0, 0), window.scrollY)")
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        let targetY = try XCTUnwrap(evalDouble(web.webView, """
        (function() {
          const span = document.querySelector('span[data-annotation-id="h_target"]');
          return span ? span.getBoundingClientRect().top + window.scrollY : -1;
        })();
        """))
        XCTAssertGreaterThan(targetY, 1500, "Target highlight must be far offscreen")

        // Reveal the highlight (with prefix/suffix/cfi/quote).
        wc.reveal(ReadingPosition(
            page: nil, cfi: hTarget.cfi, section: hTarget.section, quote: hTarget.quote,
            prefix: hTarget.prefix, suffix: hTarget.suffix
        ))

        // Must land directly on h_target (not the earlier unhighlighted mention at the top!).
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) {
            let visible = self.eval(web.webView, """
            (function() {
              const span = document.querySelector('span[data-annotation-id="h_target"]');
              if (!span) return false;
              const r = span.getBoundingClientRect();
              return r.top >= 0 && r.bottom <= window.innerHeight;
            })();
            """, as: Bool.self)
            return visible == true
        }, "Revealing a repeated-quote highlight must scroll directly to the exact painted occurrence")

        // The DOM moves before callAsyncJavaScript delivers the new position to Swift.
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) {
            (session.package.state.scrollY ?? 0) > 0.3
        }, "Saved scrollY must reflect the target highlight's position in the section")
    }

    // MARK: - 4. Highlight Inside Collapsed Foldable Callout Opens and Reveals Cleanly

    func testMarkdownClickingHighlightInsideCollapsedCalloutOpensDetails() throws {
        let caseDir = try makeCaseDir("md-hl-callout")
        defer { try? FileManager.default.removeItem(at: caseDir) }

        let filler = (1...45).map { "Intro paragraph \($0) pushing the foldable callout far below the fold." }.joined(separator: "\n\n")
        let quote = "hidden insight inside foldable callout"
        let markdown = """
        # Callout Test

        \(filler)

        > [!note]- Expandable Proof
        > This contains a \(quote) that starts collapsed.
        """

        let cfi = MarkdownAnchor.make(sectionIndex: 0, anchorID: "callout-test", start: 2500, end: 2538).rawValue
        let highlight = HighlightEntry(
            id: "h_callout",
            color: 3,
            cfi: cfi,
            quote: quote,
            prefix: "This contains a ",
            suffix: " that starts collapsed.",
            section: "Callout Test"
        )

        let (doc, wc, _, web) = try openMarkdown(
            named: "callout.md",
            content: markdown,
            highlights: [highlight],
            in: caseDir
        )
        defer {
            wc.window?.close()
            doc.close()
        }

        XCTAssertEqual(eval(web.webView, "document.querySelector('details.callout')?.open === true", as: Bool.self), false)

        wc.reveal(Annotation(highlight: highlight).readingPosition)

        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) {
            let ok = self.eval(web.webView, """
            (function() {
              const details = document.querySelector('details.callout');
              const span = document.querySelector('span[data-annotation-id="h_callout"]');
              if (!details || !details.open || !span) return false;
              const r = span.getBoundingClientRect();
              return r.width > 0 && r.height > 0 && r.top >= 0 && r.bottom <= window.innerHeight;
            })();
            """, as: Bool.self)
            return ok == true
        }, "Revealing a highlight inside a collapsed callout must open the <details> and scroll it into view")
    }

    // MARK: - 5. Raw Quote Reveal Without Annotation ID Scopes to Section

    func testMarkdownRevealRawQuoteScopesToTargetSection() throws {
        let caseDir = try makeCaseDir("md-raw-quote-scope")
        defer { try? FileManager.default.removeItem(at: caseDir) }

        let phrase = "universal constructor"
        let filler = (1...40).map { "Filler paragraph \($0) separating section zero and section one." }.joined(separator: "\n\n")
        let markdown = """
        # Top Section

        First mention of \(phrase) at the very top.

        \(filler)

        ## Deep Section

        \(filler)

        Second mention of \(phrase) deep in section one.
        """

        let (doc, wc, session, web) = try openMarkdown(named: "raw-quote.md", content: markdown, in: caseDir)
        defer {
            wc.window?.close()
            doc.close()
        }

        _ = evalDouble(web.webView, "(window.scrollTo(0, 0), window.scrollY)")
        let cfi = MarkdownAnchor.make(sectionIndex: 1, anchorID: "deep-section").rawValue
        wc.reveal(ReadingPosition(page: 2, cfi: cfi, section: "Deep Section", quote: phrase))

        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 2) {
            session.page == 2 && (self.evalDouble(web.webView, "window.scrollY") ?? 0) > 1500
        }, "Revealing a raw quote in section 1 must scroll to section 1's occurrence, not section 0's (page=\(session.page))")
    }
}
