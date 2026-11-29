import Foundation
import ReaderCore
import ReaderTestSupport

func addMarkdown(_ builder: CorpusBuilder) throws {
    let chart = try builder.putSmallFile("small/assets/tide.svg", bytes(diagramSVG(3)))

    // 1. Stations.markdown (.markdown extension + wiki-link target)
    let stationsQuote = CorpusQuote(page: 1, quote: "north station", prefix: "The ", suffix: " sits at the end of the granite jetty.")
    let stationsSource = """
    # Stations

    \(stationsQuote.sentence)

    Tide gauges report every thirty minutes.
    """
    let stationsParsed = MarkdownDocumentModel.parse(source: stationsSource, fileName: "Stations.markdown")
    let stationsExpect = CorpusExpectations(
        opens: true,
        pages: 1,
        toc: [CorpusTOCEntry("Stations")],
        text: [CorpusTextCheck(page: 1, contains: "north station")],
        quotes: [stationsQuote]
    )
    try validateExpectations(
        stationsExpect,
        pages: stationsParsed.bookText().pages.map(\.text),
        toc: stationsParsed.headings.map { CorpusTOCEntry($0.title, depth: max(0, $0.level - 1)) },
        id: "markdown-stations"
    )
    let stationsRes = try builder.addSmallBook(
        id: "markdown-stations",
        file: "small/Stations.markdown",
        format: .markdown,
        tags: ["text-layer", "wiki-target"],
        data: bytes(stationsSource),
        expect: stationsExpect
    )

    // 2. journal.md (.md extension: front matter, wiki links resolved & missing, inline & block LaTeX, local & missing images, 3 sections, newEdition)
    let journalQuotes = [
        CorpusQuote(page: 1, quote: "dawn barometer", prefix: "Log the ", suffix: " before checking the pier."),
        CorpusQuote(page: 2, quote: "drift velocity", prefix: "Compute ", suffix: " across the channel narrows."),
        CorpusQuote(page: 3, quote: "salinity probe", prefix: "Rinse the ", suffix: " in distilled water afterward."),
    ]
    let journalSource = """
    ---
    title: Field journal
    tags: [survey, coastal]
    ---

    # Field journal

    \(journalQuotes[0].sentence)

    Cross-reference [[Stations]] and [[Absent Station]].

    ## Observations

    \(journalQuotes[1].sentence)

    Inline math $x^2 + y^2 = r^2$ and $\\alpha + \\beta$.

    $$
    \\frac{a}{b} = c
    $$

    ![Tide chart](assets/tide.svg)

    ![Missing chart](assets/absent.svg)

    ## Measurements

    \(journalQuotes[2].sentence)
    """
    let journalParsed = MarkdownDocumentModel.parse(source: journalSource, fileName: "journal.md")
    try require(journalParsed.frontMatter?.title == "Field journal", "markdown-journal: missing front matter title")
    try require(journalParsed.frontMatter?.tags == ["survey", "coastal"], "markdown-journal: front matter tags mismatch")

    let journalExpect = CorpusExpectations(
        opens: true,
        pages: 3,
        toc: [
            CorpusTOCEntry("Field journal", depth: 0),
            CorpusTOCEntry("Observations", depth: 1),
            CorpusTOCEntry("Measurements", depth: 1),
        ],
        text: [
            CorpusTextCheck(page: 1, contains: "dawn barometer"),
            CorpusTextCheck(page: 2, contains: "drift velocity"),
            CorpusTextCheck(page: 3, contains: "salinity probe"),
        ],
        quotes: journalQuotes,
        links: [
            CorpusLink(page: 1, text: "Stations", target: "Stations", resolves: true),
            CorpusLink(page: 1, text: "Absent Station", target: "Absent Station", resolves: false),
        ],
        images: [
            CorpusImage(page: 2, src: "assets/tide.svg", exists: true),
            CorpusImage(page: 2, src: "assets/absent.svg", exists: false),
        ],
        math: CorpusMath(inline: 2, block: 1),
        frontMatter: CorpusFrontMatter(title: "Field journal", tags: ["survey", "coastal"])
    )
    try validateExpectations(
        journalExpect,
        pages: journalParsed.bookText().pages.map(\.text),
        toc: journalParsed.headings.map { CorpusTOCEntry($0.title, depth: max(0, $0.level - 1)) },
        compareTOCDepth: true,
        id: "markdown-journal"
    )
    _ = try builder.addSmallBook(
        id: "markdown-journal",
        file: "small/journal.md",
        format: .markdown,
        tags: [
            "text-layer", "front-matter", "wiki-resolved", "wiki-missing",
            "latex-inline", "latex-block", "local-image", "missing-image",
        ],
        data: bytes(journalSource),
        expect: journalExpect,
        resources: [stationsRes, chart],
        variants: CorpusVariants(newEdition: "markdown-journal-v2")
    )

    // Verify wiki-link resolution on disk using ReaderCore's MarkdownWikiLinkResolver.
    let journalPath = builder.root.appendingPathComponent("small/journal.md").path
    let fs = LocalFileSystem()
    let resolved = MarkdownWikiLinkResolver.resolve(
        target: "Stations",
        heading: nil,
        currentFilePath: journalPath,
        vaultRoot: nil,
        fs: fs
    )
    try require(
        resolved == .file(path: builder.root.appendingPathComponent(stationsRes.file).path, headingAnchor: nil),
        "markdown-journal: [[Stations]] did not resolve to small/Stations.markdown"
    )
    let missing = MarkdownWikiLinkResolver.resolve(
        target: "Absent Station",
        heading: nil,
        currentFilePath: journalPath,
        vaultRoot: nil,
        fs: fs
    )
    try require(missing == .notFound(target: "Absent Station"), "markdown-journal: [[Absent Station]] unexpectedly resolved")

    // Verify inline and block math rendering via ReaderCore's LaTeXMathRenderer.
    try require(LaTeXMathRenderer.render("x^2 + y^2 = r^2", display: false).mathML.contains("<math"), "markdown-journal: inline math failed")
    try require(LaTeXMathRenderer.render("\\frac{a}{b} = c", display: true).mathML.contains("<math"), "markdown-journal: block math failed")

    // 3. journal-v2.md (new edition variant of journal.md for re-anchoring)
    let journalV2Source = """
    ---
    title: Field journal (Revised)
    tags: [survey, coastal]
    ---

    # Preface

    Added winter calibration preface before original chapters.

    # Field journal

    Log the dawn barometer before checking the pier.

    ## Observations

    Measure drift velocity along the outer sandbar instead.

    ## Measurements

    Store the optical thermometer inside its padded case.
    """
    let journalV2Parsed = MarkdownDocumentModel.parse(source: journalV2Source, fileName: "journal-v2.md")
    let mdReanchor = CorpusReanchor(
        from: "markdown-journal",
        results: [
            CorpusReanchorResult(quote: "dawn barometer", prefix: "Log the ", suffix: " before checking the pier.", page: 1, outcome: .exactContext, newPage: 2),
            CorpusReanchorResult(quote: "drift velocity", prefix: "Compute ", suffix: " across the channel narrows.", page: 2, outcome: .quoteOnly, newPage: 3),
            CorpusReanchorResult(quote: "salinity probe", prefix: "Rinse the ", suffix: " in distilled water afterward.", page: 3, outcome: .unresolved, newPage: nil),
        ]
    )
    let journalV2Expect = CorpusExpectations(
        opens: true,
        pages: 4,
        toc: [
            CorpusTOCEntry("Preface", depth: 0),
            CorpusTOCEntry("Field journal", depth: 0),
            CorpusTOCEntry("Observations", depth: 1),
            CorpusTOCEntry("Measurements", depth: 1),
        ],
        text: [CorpusTextCheck(page: 2, contains: "dawn barometer")],
        quotes: [CorpusQuote(page: 4, quote: "optical thermometer", prefix: "Store the ", suffix: " inside its padded case.")],
        frontMatter: CorpusFrontMatter(title: "Field journal (Revised)", tags: ["survey", "coastal"]),
        reanchor: mdReanchor
    )
    try validateExpectations(
        journalV2Expect,
        pages: journalV2Parsed.bookText().pages.map(\.text),
        toc: journalV2Parsed.headings.map { CorpusTOCEntry($0.title, depth: max(0, $0.level - 1)) },
        compareTOCDepth: true,
        id: "markdown-journal-v2"
    )
    try validateReanchor(mdReanchor, in: journalV2Parsed.textCorpus(), id: "markdown-journal-v2")
    try builder.addSmallBook(
        id: "markdown-journal-v2",
        file: "small/journal-v2.md",
        format: .markdown,
        tags: ["text-layer", "front-matter", "new-edition", "reanchor"],
        data: bytes(journalV2Source),
        expect: journalV2Expect
    )

    // 4. languages.mdown (.mdown extension + code in every language SyntaxHighlighter knows)
    let snippets: [(lang: String, code: String)] = [
        ("swift", "struct Tide { let meters: Int = 2 }"),
        ("python", "def tide_height(level): return level + 2"),
        ("javascript", "const tide = 2; function read() { return tide; }"),
        ("typescript", "const tide: number = 2; export type Gauge = string;"),
        ("rust", "pub fn tide() -> i32 { let level = 2; level }"),
        ("go", "package main\nfunc tide() int { return 2 }"),
        ("bash", "if [ -n \"$TIDE\" ]; then echo \"high\"; fi"),
        ("json", "{\"tide\": true, \"meters\": 2}"),
        ("yaml", "tide: true\nmeters: 2"),
        ("html", "<section class=\"tide\"><p>High water</p></section>"),
        ("css", "@media screen { .tide { color: navy; } }"),
        ("sql", "SELECT station, depth FROM soundings WHERE depth > 2;"),
        ("c", "const int tide = 2; /* meters */"),
        ("cpp", "constexpr int tide = 2; // meters"),
        ("markdown", "# Tide Summary\n- High water at dawn"),
    ]
    for snippet in snippets {
        let highlighted = SyntaxHighlighter.highlight(code: snippet.code, language: snippet.lang)
        try require(
            highlighted.contains("<span class=\"tok-"),
            "markdown-languages: SyntaxHighlighter emitted no tokens for '\(snippet.lang)'"
        )
    }
    let langQuote = CorpusQuote(page: 1, quote: "tokenizer roster", prefix: "Verify the ", suffix: " against every supported language.")
    let fences = snippets.map { "```\($0.lang)\n\($0.code)\n```" }.joined(separator: "\n\n")
    let langSource = "# Languages\n\n\(langQuote.sentence)\n\n\(fences)\n"
    let langParsed = MarkdownDocumentModel.parse(source: langSource, fileName: "languages.mdown")
    let langExpect = CorpusExpectations(
        opens: true,
        pages: 1,
        toc: [CorpusTOCEntry("Languages")],
        text: [CorpusTextCheck(page: 1, contains: "tokenizer roster")],
        quotes: [langQuote],
        codeLanguages: snippets.map(\.lang)
    )
    try validateExpectations(
        langExpect,
        pages: langParsed.bookText().pages.map(\.text),
        toc: langParsed.headings.map { CorpusTOCEntry($0.title) },
        id: "markdown-languages"
    )
    try builder.addSmallBook(
        id: "markdown-languages",
        file: "small/languages.mdown",
        format: .markdown,
        tags: ["text-layer", "code-fences"],
        data: bytes(langSource),
        expect: langExpect
    )

    // 5. invalid-utf8.md (broken UTF-8)
    let invalidUTF8 = bytes("# Invalid UTF-8\n\n") + Data([0xc3, 0x28]) + bytes("\n")
    try require(String(data: invalidUTF8, encoding: .utf8) == nil, "markdown-invalid-utf8: bytes decoded as valid UTF-8")
    try builder.addSmallBook(
        id: "markdown-invalid-utf8",
        file: "small/invalid-utf8.md",
        format: .markdown,
        tags: ["broken", "invalid-utf8"],
        data: invalidUTF8,
        expect: .broken("invalid-utf8")
    )

    // 6. Tier L: 50,000-line Markdown (manifest entry; generated via --tier L)
    let largeMDExpect = CorpusExpectations(
        opens: true,
        pages: 500,
        toc: (1...500).map { CorpusTOCEntry("Section \($0)") },
        text: [
            CorpusTextCheck(page: 1, contains: "Opening archive transect"),
            CorpusTextCheck(page: 250, contains: "Mid-archive tidal model"),
            CorpusTextCheck(page: 500, contains: "Closing archive summary"),
        ],
        quotes: [
            CorpusQuote(page: 1, quote: "archive transect", prefix: "Opening ", suffix: " establishes the fifty-thousand-line baseline."),
            CorpusQuote(page: 250, quote: "harmonic coefficient", prefix: "Mid-archive tidal model refines the ", suffix: " across deep basins."),
            CorpusQuote(page: 500, quote: "bathymetric ledger", prefix: "Closing archive summary seals the ", suffix: " for verification."),
        ],
        codeLanguages: ["swift", "python", "sql", "json"],
        math: CorpusMath(inline: 500, block: 500)
    )
    try builder.addGeneratedBook(
        id: "markdown-50k-lines",
        file: "generated/large-50k.md",
        format: .markdown,
        tier: .large,
        tags: ["text-layer", "large", "50k-lines", "code-fences", "latex-inline", "latex-block"],
        expect: largeMDExpect
    )
}

/// Generates `generated/large-50k.md` (>= 50,000 lines, 500 sections) and validates with `MarkdownDocumentModel`.
func generateLarge50kMarkdown(to destination: URL, expected: CorpusExpectations) throws {
    let sectionCount = 500
    let langs = ["swift", "python", "sql", "json"]
    var lines: [String] = []
    lines.reserveCapacity(52_000)

    for idx in 1...sectionCount {
        lines.append("# Section \(idx)")
        lines.append("")
        if idx == 1 {
            lines.append("Opening archive transect establishes the fifty-thousand-line baseline.")
        } else if idx == 250 {
            lines.append("Mid-archive tidal model refines the harmonic coefficient across deep basins.")
        } else if idx == 500 {
            lines.append("Closing archive summary seals the bathymetric ledger for verification.")
        } else {
            lines.append("Transect \(idx) summarizes coastal observations and tide readings.")
        }
        lines.append("")
        lines.append("Inline formula for transect \(idx): $h_{\(idx)} = a \\cos(\\omega t) + \(idx % 9)$.")
        lines.append("")
        lines.append("$$")
        lines.append("\\int_0^{\(idx)} f(t)\\,dt = \\frac{\(idx)}{2}")
        lines.append("$$")
        lines.append("")
        let lang = langs[(idx - 1) % langs.count]
        lines.append("```\(lang)")
        switch lang {
        case "swift":
            lines.append("let section\(idx) = \(idx) * 2")
        case "python":
            lines.append("def measure_\(idx)(): return \(idx) * 2")
        case "sql":
            lines.append("SELECT depth FROM soundings WHERE transect = \(idx);")
        default:
            lines.append("{\"transect\": \(idx), \"valid\": true}")
        }
        lines.append("```")
        lines.append("")
        // 86 prose/list lines per section -> ~102 lines/section × 500 sections ≈ 51,000 lines.
        for row in 1...86 {
            lines.append("- Record \(idx).\(row): depth \((idx * 7 + row * 3) % 120 + 5)m, bearing \((idx * 11 + row * 5) % 360) deg, station \((idx + row) % 24 + 1).")
        }
        lines.append("")
    }

    try require(lines.count >= 50_000, "markdown-50k-lines: expected >= 50,000 lines, got \(lines.count)")
    let source = lines.joined(separator: "\n") + "\n"
    let parsed = MarkdownDocumentModel.parse(source: source, fileName: "large-50k.md")
    try validateExpectations(
        expected,
        pages: parsed.bookText().pages.map(\.text),
        toc: parsed.headings.map { CorpusTOCEntry($0.title) },
        id: "markdown-50k-lines"
    )
    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    try bytes(source).write(to: destination, options: .atomic)
}
