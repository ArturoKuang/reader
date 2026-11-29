import XCTest
@testable import ReaderE2ECore

final class ExpansionAndSelectorTests: XCTestCase {
    func testManifestExpansionAndFiltering() throws {
        let manifestJSON = """
        {
          "version": 1,
          "books": [
            {
              "id": "pdf-text-10p",
              "file": "small/text-10p.pdf",
              "format": "pdf",
              "tier": "S",
              "platforms": ["mac", "phone"],
              "tags": ["text-layer", "outline"],
              "expect": {
                "opens": true,
                "pages": 10,
                "quotes": [{ "page": 3, "quote": "brown fox", "prefix": "The quick ", "suffix": " jumps" }]
              }
            },
            {
              "id": "epub-v3",
              "file": "small/sample.epub",
              "format": "epub",
              "tier": "S",
              "platforms": ["mac", "phone"],
              "tags": ["text-layer"],
              "expect": { "opens": true, "pages": 4, "quotes": [{ "quote": "chapter one" }] }
            },
            {
              "id": "pdf-scanned",
              "file": "small/scanned.pdf",
              "format": "pdf",
              "tier": "S",
              "platforms": ["mac"],
              "tags": ["scanned"]
            },
            {
              "id": "phone-only",
              "file": "small/phone.epub",
              "format": "epub",
              "tier": "S",
              "platforms": ["phone"],
              "tags": ["text-layer"]
            }
          ]
        }
        """
        let manifest = try CorpusManifest.parse(data: Data(manifestJSON.utf8), rootDirectory: "/corpus")

        let prFlow = try FlowParser.parse(yaml: """
        name: Highlight flow
        tags: [pr, annotations]
        books:
          formats: [pdf, epub]
          tier: S
          tags: [text-layer]
        storage: [sidecar, fallback, vault]
        ---
        - launchApp
        """, sourcePath: "highlight.yaml")

        let soakFlow = try FlowParser.parse(yaml: """
        name: Soak flow
        tags: [soak]
        ---
        - launchApp
        """, sourcePath: "soak.yaml")

        // Filter by tag `pr`: 2 matching books (pdf-text-10p, epub-v3) × 3 storages = 6 cases
        let expanded = FlowExpander.expand(
            flows: [prFlow, soakFlow],
            manifest: manifest,
            includeTags: ["pr"],
            excludeTags: ["soak"]
        )
        XCTAssertEqual(expanded.count, 6)
        XCTAssertEqual(Set(expanded.compactMap { $0.book?.id }), ["pdf-text-10p", "epub-v3"])

        // Check variables populated from manifest quote & storage
        let firstCase = try XCTUnwrap(expanded.first)
        let vars = firstCase.baseVariables()
        XCTAssertEqual(vars["book.id"], "pdf-text-10p")
        XCTAssertEqual(vars["book.format"], "pdf")
        XCTAssertEqual(vars["book.quote"], "brown fox")
        XCTAssertEqual(vars["book.quote.prefix"], "The quick ")
        XCTAssertEqual(vars["book.path"], "/corpus/small/text-10p.pdf")
        XCTAssertEqual(vars["storage"], "sidecar")

        // CLI overrides narrow to pdf + vault -> 1 case
        let narrowed = FlowExpander.expand(
            flows: [prFlow, soakFlow],
            manifest: manifest,
            cliBooksFilter: BooksFilter.parseCLIFilter("pdf"),
            cliStorageModes: [.vault],
            includeTags: ["pr"]
        )
        XCTAssertEqual(narrowed.count, 1)
        XCTAssertEqual(narrowed[0].book?.id, "pdf-text-10p")
        XCTAssertEqual(narrowed[0].storage, .vault)
    }

    func testSelectorMatchingTextRegexIDIndexChildOfAndVisibility() throws {
        let tree = ElementTreeResult(windows: [
            WindowTree(
                title: "text-10p.pdf",
                isKey: true,
                frame: ElementRect(x: 0, y: 0, width: 1000, height: 800),
                root: ElementNode(
                    ref: "w1",
                    role: "AXWindow",
                    title: "text-10p.pdf",
                    frame: ElementRect(x: 0, y: 0, width: 1000, height: 800),
                    children: [
                        ElementNode(
                            ref: "toolbar",
                            role: "AXToolbar",
                            identifier: "reader-toolbar",
                            frame: ElementRect(x: 0, y: 0, width: 1000, height: 44),
                            children: [
                                ElementNode(
                                    ref: "b1",
                                    role: "AXButton",
                                    title: "Highlight 1",
                                    identifier: "highlight-color-1",
                                    frame: ElementRect(x: 10, y: 8, width: 24, height: 24)
                                ),
                                ElementNode(
                                    ref: "b2",
                                    role: "AXButton",
                                    label: "Highlight 2",
                                    identifier: "highlight-color-2",
                                    frame: ElementRect(x: 40, y: 8, width: 24, height: 24)
                                ),
                            ]
                        ),
                        ElementNode(
                            ref: "sidebar",
                            role: "AXGroup",
                            identifier: "reader-sidebar",
                            frame: ElementRect(x: 0, y: 44, width: 240, height: 756),
                            children: [
                                ElementNode(
                                    ref: "s1",
                                    role: "AXStaticText",
                                    value: "Highlight 99",
                                    frame: ElementRect(x: 10, y: 60, width: 200, height: 20)
                                ),
                                ElementNode(
                                    ref: "offscreen",
                                    role: "AXStaticText",
                                    title: "Offscreen Item",
                                    frame: ElementRect(x: 10, y: 2000, width: 200, height: 20)
                                ),
                            ]
                        ),
                    ]
                )
            ),
            WindowTree(
                title: "Words",
                isKey: false,
                frame: ElementRect(x: 50, y: 50, width: 400, height: 500),
                root: ElementNode(
                    ref: "w2",
                    role: "AXWindow",
                    title: "Words",
                    frame: ElementRect(x: 50, y: 50, width: 400, height: 500),
                    children: [
                        ElementNode(
                            ref: "word-row",
                            role: "AXStaticText",
                            title: "epistemology",
                            frame: ElementRect(x: 60, y: 100, width: 120, height: 20)
                        ),
                    ]
                )
            ),
        ])

        // id: match
        let byID = try SelectorMatcher.resolve(Selector(id: "highlight-color-2"), in: tree, requireVisible: true)
        XCTAssertEqual(byID.node.ref, "b2")

        // text: regex matches title, label, and value; index picks match #2 (s1)
        let byRegex = try SelectorMatcher.resolve(Selector(text: #"Highlight \d+"#, index: 2), in: tree, requireVisible: true)
        XCTAssertEqual(byRegex.node.ref, "s1")

        // childOf: scopes to toolbar only
        let inToolbar = try SelectorMatcher.matchAll(
            Selector(text: #"Highlight \d+"#, childOf: Selector(id: "reader-toolbar")),
            in: tree,
            requireVisible: true
        )
        XCTAssertEqual(inToolbar.map(\.node.ref), ["b1", "b2"])

        // Offscreen item outside window bounds is excluded when requireVisible is true
        let offscreen = try SelectorMatcher.matchAll(Selector(text: "Offscreen Item"), in: tree, requireVisible: true)
        XCTAssertTrue(offscreen.isEmpty)

        // window: selects non-key secondary window
        let inWordsWindow = try SelectorMatcher.resolve(
            Selector(text: "epistemology", window: "Words"),
            in: tree,
            requireVisible: true
        )
        XCTAssertEqual(inWordsWindow.node.ref, "word-row")

        // Hierarchy formatter prints readable tree
        let formatted = SelectorMatcher.formatHierarchy(tree)
        XCTAssertTrue(formatted.contains("Window \"text-10p.pdf\" [key]"))
        XCTAssertTrue(formatted.contains("id=highlight-color-1"))
    }

    func testCLIArgumentParsing() throws {
        let cmd = try ReaderFlowCLI.parseArguments([
            "test", "Tests/E2E/flows",
            "--include-tags", "pr,smoke",
            "--exclude-tags", "soak",
            "--books", "pdf,tier:S",
            "--storage", "sidecar,vault",
            "--format", "junit",
            "--output", "/private/tmp/out.xml",
            "--app", "/tmp/Reader.app",
            "--manifest", "testdata/corpus/manifest.json",
            "--no-leaks",
            "--jobs", "4",
        ])
        guard case .test(let opts) = cmd else {
            XCTFail("Expected .test command")
            return
        }
        XCTAssertEqual(opts.path, "Tests/E2E/flows")
        XCTAssertEqual(opts.includeTags, ["pr", "smoke"])
        XCTAssertEqual(opts.excludeTags, ["soak"])
        XCTAssertEqual(opts.booksFilter?.formats, [.pdf])
        XCTAssertEqual(opts.booksFilter?.tiers, ["S"])
        XCTAssertEqual(opts.storageModes, [.sidecar, .vault])
        XCTAssertEqual(opts.format, "junit")
        XCTAssertEqual(opts.outputPath, "/private/tmp/out.xml")
        XCTAssertEqual(opts.appPath, "/tmp/Reader.app")
        XCTAssertFalse(opts.runLeaks)
        XCTAssertEqual(opts.jobs, 4)

        XCTAssertThrowsError(try ReaderFlowCLI.parseArguments(["test", "Tests/E2E/flows", "--jobs", "0"]))
        XCTAssertThrowsError(try ReaderFlowCLI.parseArguments(["test", "Tests/E2E/flows", "--jobs", "abc"]))

        let growthFlow = FlowFile(
            sourcePath: "growth.yaml",
            header: FlowHeader(name: "Growth", tags: ["pr", "growth"]),
            steps: []
        )
        let normalFlow = FlowFile(
            sourcePath: "normal.yaml",
            header: FlowHeader(name: "Normal", tags: ["pr"]),
            steps: []
        )
        XCTAssertTrue(ReaderFlowCLI.isExclusiveCase(ExpandedFlowCase(flow: growthFlow, book: nil, storage: .sidecar, corpusRoot: "/tmp")))
        XCTAssertFalse(ReaderFlowCLI.isExclusiveCase(ExpandedFlowCase(flow: normalFlow, book: nil, storage: .sidecar, corpusRoot: "/tmp")))

        let perFlowCmd = try ReaderFlowCLI.parseArguments(["test", "Tests/E2E/flows", "--leaks-mode", "per-flow"])
        guard case .test(let perFlowOpts) = perFlowCmd else {
            XCTFail("Expected .test")
            return
        }
        XCTAssertEqual(perFlowOpts.leaksMode, .perFlow)
        XCTAssertTrue(perFlowOpts.runLeaks)
        XCTAssertThrowsError(try ReaderFlowCLI.parseArguments(["test", "Tests/E2E/flows", "--leaks-mode", "bogus"]))

        let pdfBook = CorpusBook(id: "p1", file: "a.pdf", format: .pdf, tier: "S")
        let epubBook = CorpusBook(id: "e1", file: "b.epub", format: .epub, tier: "S")
        let sampleCases = [
            ExpandedFlowCase(flow: normalFlow, book: pdfBook, storage: .sidecar, corpusRoot: "/tmp"),
            ExpandedFlowCase(flow: normalFlow, book: pdfBook, storage: .fallback, corpusRoot: "/tmp"),
            ExpandedFlowCase(flow: normalFlow, book: epubBook, storage: .sidecar, corpusRoot: "/tmp"),
        ]
        XCTAssertEqual(ReaderFlowCLI.leaksFlags(for: sampleCases, mode: .all), [true, true, true])
        XCTAssertEqual(ReaderFlowCLI.leaksFlags(for: sampleCases, mode: .perFlow), [true, false, true])
        XCTAssertEqual(ReaderFlowCLI.leaksFlags(for: sampleCases, mode: .off), [false, false, false])

        let hier = try ReaderFlowCLI.parseArguments(["hierarchy", "--socket", "/private/tmp/e2e.sock", "--json"])
        XCTAssertEqual(hier, .hierarchy(HierarchyOptions(socketPath: "/private/tmp/e2e.sock", window: nil, json: true)))
    }

    func testCorpusManifestDecodesMixedStringAndObjectTOCEntries() throws {
        let json = """
        {
          "version": 1,
          "books": [
            {
              "id": "pdf-outline",
              "file": "small/outline.pdf",
              "format": "pdf",
              "tier": "S",
              "platforms": ["mac"],
              "expect": {
                "opens": true,
                "pages": 6,
                "toc": ["Chapter 1", {"title": "Section 1.1", "depth": 1}, {"title": "Section 1.2", "depth": 1}]
              }
            }
          ]
        }
        """
        let manifest = try CorpusManifest.parse(data: Data(json.utf8), rootDirectory: "/corpus")
        XCTAssertEqual(manifest.books.count, 1)
        XCTAssertEqual(manifest.books[0].expect?.toc, ["Chapter 1", "Section 1.1", "Section 1.2"])
    }

    func testPrepareSessionKeepsUnixSocketPathWithinSunPathLimit() throws {
        let launcher = IsolatedAppLauncher(appBundlePath: "/nonexistent/Reader.app")
        let session = try launcher.prepareSession(
            label: "very-long-flow-name-highlight-save-reopen-pdf-text-10p-application-support-fallback",
            book: nil,
            corpusRoot: "/corpus",
            storage: .sidecar
        )
        defer { launcher.cleanup(session: session, keepEvidence: false) }
        XCTAssertLessThan(session.socketPath.utf8.count, 103, "Unix socket path exceeded sockaddr_un.sun_path limit: \(session.socketPath)")
    }
}
