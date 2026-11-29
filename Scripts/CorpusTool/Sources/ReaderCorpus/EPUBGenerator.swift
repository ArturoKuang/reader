import Foundation
import ReaderCore
import ReaderTestSupport

private let containerXML = """
<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="OPS/book.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>
"""

private struct EPUBChapter {
    var id: String
    var href: String
    var title: String
    var bodyHTML: String
}

private func buildEPUBData(
    identifier: String,
    title: String,
    language: String,
    version2: Bool = false,
    fixedLayout: Bool = false,
    rtl: Bool = false,
    verticalJapanese: Bool = false,
    chapters: [EPUBChapter],
    extraFiles: [(href: String, id: String, mediaType: String, data: Data)] = [],
    compressed: Bool = false
) throws -> Data {
    var entries: [ZipEntry] = [
        ZipEntry(name: "mimetype", data: bytes("application/epub+zip")),
        ZipEntry(name: "META-INF/container.xml", data: bytes(containerXML)),
    ]
    var manifestItems = ""

    func addOPS(_ href: String, _ data: Data) {
        entries.append(ZipEntry(name: "OPS/\(href)", data: data))
    }

    func addManifest(_ id: String, _ href: String, _ mediaType: String, properties: String = "") {
        let props = properties.isEmpty ? "" : " properties=\"\(properties)\""
        manifestItems += "<item id=\"\(id)\" href=\"\(href)\" media-type=\"\(mediaType)\"\(props)/>\n"
    }

    let dirAttr = rtl ? " dir=\"rtl\"" : ""
    let viewport = fixedLayout ? "<meta name=\"viewport\" content=\"width=600, height=800\"/>" : ""
    let style = verticalJapanese
        ? "<style>html { writing-mode: vertical-rl; -webkit-writing-mode: vertical-rl; }</style>"
        : ""

    func wrapXHTML(title: String, body: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="\(language)"\(dirAttr)>
        <head><meta charset="utf-8"/><title>\(title)</title>\(viewport)\(style)</head>
        <body>\(body)</body></html>
        """
    }

    for extra in extraFiles {
        addOPS(extra.href, extra.data)
        addManifest(extra.id, extra.href, extra.mediaType)
    }

    for chapter in chapters {
        let html = wrapXHTML(title: chapter.title, body: "<h1 id=\"top\">\(chapter.title)</h1>\n\(chapter.bodyHTML)")
        addOPS(chapter.href, bytes(html))
        addManifest(chapter.id, chapter.href, "application/xhtml+xml")
    }

    if version2 {
        addManifest("ncx", "toc.ncx", "application/x-dtbncx+xml")
        let navPoints = chapters.enumerated().map { idx, ch in
            "<navPoint id=\"n\(idx + 1)\" playOrder=\"\(idx + 1)\"><navLabel><text>\(ch.title)</text></navLabel><content src=\"\(ch.href)\"/></navPoint>"
        }.joined(separator: "\n")
        let ncx = """
        <?xml version="1.0" encoding="UTF-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
        <head><meta name="dtb:uid" content="\(identifier)"/></head>
        <docTitle><text>\(title)</text></docTitle>
        <navMap>
        \(navPoints)
        </navMap></ncx>
        """
        addOPS("toc.ncx", bytes(ncx))
    } else {
        addManifest("nav", "nav.xhtml", "application/xhtml+xml", properties: "nav")
        let listItems = chapters.map { "<li><a href=\"\($0.href)\">\($0.title)</a></li>" }.joined(separator: "\n")
        let navBody = "<nav epub:type=\"toc\"><ol>\n\(listItems)\n</ol></nav>"
        addOPS("nav.xhtml", bytes(wrapXHTML(title: "Contents", body: navBody)))
    }

    let modified = version2 ? "" : "<meta property=\"dcterms:modified\">2000-01-01T00:00:00Z</meta>"
    let layoutMeta = fixedLayout ? "<meta property=\"rendition:layout\">pre-paginated</meta>" : ""
    let spineAttrs: String
    if version2 {
        spineAttrs = "toc=\"ncx\""
    } else if rtl || verticalJapanese {
        spineAttrs = "page-progression-direction=\"rtl\""
    } else {
        spineAttrs = ""
    }
    let spineRefs = chapters.map { "<itemref idref=\"\($0.id)\"/>" }.joined(separator: "\n")
    let opf = """
    <?xml version="1.0" encoding="UTF-8"?>
    <package xmlns="http://www.idpf.org/2007/opf" version="\(version2 ? "2.0" : "3.0")" unique-identifier="uid">
    <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="uid">\(identifier)</dc:identifier>
    <dc:title>\(title)</dc:title>
    <dc:language>\(language)</dc:language>
    \(modified)\(layoutMeta)
    </metadata>
    <manifest>
    \(manifestItems)</manifest>
    <spine \(spineAttrs)>
    \(spineRefs)
    </spine>
    </package>
    """
    addOPS("book.opf", bytes(opf))
    return try ZipArchive.write(entries, compressed: compressed)
}

func addEPUBs(_ builder: CorpusBuilder) throws {
    // 1. EPUB 2 (NCX TOC)
    do {
        let quote = CorpusQuote(page: 1, quote: "brass sextant", prefix: "Calibrate the ", suffix: " before noon.")
        let data = try buildEPUBData(
            identifier: "urn:reader:corpus:epub2-ncx",
            title: "Coastal Atlas (EPUB 2)",
            language: "en",
            version2: true,
            chapters: [
                EPUBChapter(id: "c1", href: "one.xhtml", title: "Chapter 1", bodyHTML: "<p>\(quote.sentence)</p>"),
                EPUBChapter(id: "c2", href: "two.xhtml", title: "Chapter 2", bodyHTML: "<p>Second sounding station recorded at dusk.</p>"),
            ]
        )
        let parsed = try EPUBBook(data: data)
        let expect = CorpusExpectations(
            opens: true,
            pages: 2,
            toc: [CorpusTOCEntry("Chapter 1"), CorpusTOCEntry("Chapter 2")],
            text: [CorpusTextCheck(page: 1, contains: "brass sextant")],
            quotes: [quote],
            rendition: CorpusRendition(language: "en")
        )
        try validateExpectations(expect, pages: parsed.bookText().pages.map(\.text), toc: parsed.toc.map { CorpusTOCEntry($0.title) }, id: "epub-v2-ncx")
        try builder.addSmallBook(
            id: "epub-v2-ncx",
            file: "small/epub2-ncx.epub",
            format: .epub,
            tags: ["text-layer", "epub2", "ncx-toc"],
            data: data,
            expect: expect
        )
    }

    // 2. EPUB 3 (nav TOC) + newEdition variant for re-anchoring
    do {
        let quotes = [
            CorpusQuote(page: 1, quote: "tidal observatory", prefix: "Morning crews open the ", suffix: " at six."),
            CorpusQuote(page: 2, quote: "granite breakwater", prefix: "Waves strike the ", suffix: " during spring tides."),
            CorpusQuote(page: 3, quote: "cedar sounding pole", prefix: "Keep the ", suffix: " dry in the boathouse."),
        ]
        let data = try buildEPUBData(
            identifier: "urn:reader:corpus:epub3-nav",
            title: "Harbor Survey (EPUB 3)",
            language: "en",
            chapters: [
                EPUBChapter(id: "c1", href: "ch1.xhtml", title: "Chapter 1", bodyHTML: "<p>\(quotes[0].sentence)</p>"),
                EPUBChapter(id: "c2", href: "ch2.xhtml", title: "Chapter 2", bodyHTML: "<p>\(quotes[1].sentence)</p>"),
                EPUBChapter(id: "c3", href: "ch3.xhtml", title: "Chapter 3", bodyHTML: "<p>\(quotes[2].sentence)</p>"),
            ]
        )
        let parsed = try EPUBBook(data: data)
        let expect = CorpusExpectations(
            opens: true,
            pages: 3,
            toc: [CorpusTOCEntry("Chapter 1"), CorpusTOCEntry("Chapter 2"), CorpusTOCEntry("Chapter 3")],
            text: [CorpusTextCheck(page: 1, contains: "tidal observatory")],
            quotes: quotes,
            rendition: CorpusRendition(language: "en")
        )
        try validateExpectations(expect, pages: parsed.bookText().pages.map(\.text), toc: parsed.toc.map { CorpusTOCEntry($0.title) }, id: "epub-v3-nav")
        try builder.addSmallBook(
            id: "epub-v3-nav",
            file: "small/epub3-nav.epub",
            format: .epub,
            tags: ["text-layer", "epub3", "nav-toc"],
            data: data,
            expect: expect,
            variants: CorpusVariants(newEdition: "epub-v3-nav-v2")
        )

        // 3. EPUB 3 new edition variant
        let v2Data = try buildEPUBData(
            identifier: "urn:reader:corpus:epub3-nav-v2",
            title: "Harbor Survey (Revised)",
            language: "en",
            chapters: [
                EPUBChapter(id: "c0", href: "preface.xhtml", title: "Preface", bodyHTML: "<p>Revised charts added for winter currents.</p>"),
                EPUBChapter(id: "c1", href: "ch1.xhtml", title: "Chapter 1", bodyHTML: "<p>Morning crews open the tidal observatory at six.</p>"),
                EPUBChapter(id: "c2", href: "ch2.xhtml", title: "Chapter 2", bodyHTML: "<p>Winter swells wash over the granite breakwater after midnight.</p>"),
                EPUBChapter(id: "c3", href: "ch3.xhtml", title: "Chapter 3", bodyHTML: "<p>Store the aluminum depth gauge inside the locker.</p>"),
            ]
        )
        let parsedV2 = try EPUBBook(data: v2Data)
        let reanchor = CorpusReanchor(
            from: "epub-v3-nav",
            results: [
                CorpusReanchorResult(quote: "tidal observatory", prefix: "Morning crews open the ", suffix: " at six.", page: 1, outcome: .exactContext, newPage: 2),
                CorpusReanchorResult(quote: "granite breakwater", prefix: "Waves strike the ", suffix: " during spring tides.", page: 2, outcome: .quoteOnly, newPage: 3),
                CorpusReanchorResult(quote: "cedar sounding pole", prefix: "Keep the ", suffix: " dry in the boathouse.", page: 3, outcome: .unresolved, newPage: nil),
            ]
        )
        let v2Expect = CorpusExpectations(
            opens: true,
            pages: 4,
            toc: [CorpusTOCEntry("Preface"), CorpusTOCEntry("Chapter 1"), CorpusTOCEntry("Chapter 2"), CorpusTOCEntry("Chapter 3")],
            text: [CorpusTextCheck(page: 2, contains: "tidal observatory")],
            quotes: [CorpusQuote(page: 4, quote: "aluminum depth gauge", prefix: "Store the ", suffix: " inside the locker.")],
            rendition: CorpusRendition(language: "en"),
            reanchor: reanchor
        )
        try validateExpectations(v2Expect, pages: parsedV2.bookText().pages.map(\.text), toc: parsedV2.toc.map { CorpusTOCEntry($0.title) }, id: "epub-v3-nav-v2")
        try validateReanchor(reanchor, in: parsedV2.textCorpus(), id: "epub-v3-nav-v2")
        try builder.addSmallBook(
            id: "epub-v3-nav-v2",
            file: "small/epub3-nav-v2.epub",
            format: .epub,
            tags: ["text-layer", "epub3", "nav-toc", "new-edition", "reanchor"],
            data: v2Data,
            expect: v2Expect
        )
    }

    // 4. Fixed layout
    do {
        let quote = CorpusQuote(page: 1, quote: "fixed plate", prefix: "Inspect ", suffix: " dimensions carefully.")
        let data = try buildEPUBData(
            identifier: "urn:reader:corpus:fixed-layout",
            title: "Fixed Layout Specimen",
            language: "en",
            fixedLayout: true,
            chapters: [
                EPUBChapter(id: "p1", href: "page1.xhtml", title: "Plate 1", bodyHTML: "<p>\(quote.sentence)</p>"),
                EPUBChapter(id: "p2", href: "page2.xhtml", title: "Plate 2", bodyHTML: "<p>Second pre-paginated spread.</p>"),
            ]
        )
        let parsed = try EPUBBook(data: data)
        let expect = CorpusExpectations(
            opens: true,
            pages: 2,
            toc: [CorpusTOCEntry("Plate 1"), CorpusTOCEntry("Plate 2")],
            text: [CorpusTextCheck(page: 1, contains: "fixed plate")],
            quotes: [quote],
            rendition: CorpusRendition(language: "en", layout: "pre-paginated")
        )
        try validateExpectations(expect, pages: parsed.bookText().pages.map(\.text), toc: parsed.toc.map { CorpusTOCEntry($0.title) }, id: "epub-fixed-layout")
        try builder.addSmallBook(
            id: "epub-fixed-layout",
            file: "small/fixed-layout.epub",
            format: .epub,
            tags: ["text-layer", "fixed-layout"],
            data: data,
            expect: expect
        )
    }

    // 5. Right-to-left (Arabic)
    do {
        let quote = CorpusQuote(page: 1, quote: "خريطة البحر", prefix: "نقرأ ", suffix: " عند الفجر.")
        let data = try buildEPUBData(
            identifier: "urn:reader:corpus:rtl-arabic",
            title: "أطلس الساحل",
            language: "ar",
            rtl: true,
            chapters: [
                EPUBChapter(id: "c1", href: "one.xhtml", title: "الفصل الأول", bodyHTML: "<p>\(quote.sentence)</p>"),
                EPUBChapter(id: "c2", href: "two.xhtml", title: "الفصل الثاني", bodyHTML: "<p>محطة القياس الثانية عند الميناء.</p>"),
            ]
        )
        let parsed = try EPUBBook(data: data)
        let expect = CorpusExpectations(
            opens: true,
            pages: 2,
            toc: [CorpusTOCEntry("الفصل الأول"), CorpusTOCEntry("الفصل الثاني")],
            text: [CorpusTextCheck(page: 1, contains: "خريطة البحر")],
            quotes: [quote],
            rendition: CorpusRendition(language: "ar", direction: "rtl")
        )
        try validateExpectations(expect, pages: parsed.bookText().pages.map(\.text), toc: parsed.toc.map { CorpusTOCEntry($0.title) }, id: "epub-rtl-arabic")
        try builder.addSmallBook(
            id: "epub-rtl-arabic",
            file: "small/rtl-arabic.epub",
            format: .epub,
            tags: ["text-layer", "rtl", "arabic"],
            data: data,
            expect: expect
        )
    }

    // 6. Vertical Japanese
    do {
        let quote = CorpusQuote(page: 1, quote: "海の地図", prefix: "朝に", suffix: "を開く。")
        let data = try buildEPUBData(
            identifier: "urn:reader:corpus:vertical-japanese",
            title: "沿岸記録",
            language: "ja",
            verticalJapanese: true,
            chapters: [
                EPUBChapter(id: "c1", href: "one.xhtml", title: "第一章", bodyHTML: "<p>\(quote.sentence)</p>"),
                EPUBChapter(id: "c2", href: "two.xhtml", title: "第二章", bodyHTML: "<p>夕方の潮位を測る。</p>"),
            ]
        )
        let parsed = try EPUBBook(data: data)
        let expect = CorpusExpectations(
            opens: true,
            pages: 2,
            toc: [CorpusTOCEntry("第一章"), CorpusTOCEntry("第二章")],
            text: [CorpusTextCheck(page: 1, contains: "海の地図")],
            quotes: [quote],
            rendition: CorpusRendition(language: "ja", direction: "rtl", writingMode: "vertical-rl")
        )
        try validateExpectations(expect, pages: parsed.bookText().pages.map(\.text), toc: parsed.toc.map { CorpusTOCEntry($0.title) }, id: "epub-vertical-japanese")
        try builder.addSmallBook(
            id: "epub-vertical-japanese",
            file: "small/vertical-japanese.epub",
            format: .epub,
            tags: ["text-layer", "vertical", "japanese"],
            data: data,
            expect: expect
        )
    }

    // 7. Footnotes and internal links
    do {
        let quote = CorpusQuote(page: 1, quote: "estuary gauge", prefix: "Check the ", suffix: " before departure.")
        let ch1Body = """
        <p>\(quote.sentence)</p>
        <p>See <a id="ref1" epub:type="noteref" href="two.xhtml#fn1">Field note 1</a> and <a href="two.xhtml#top">Chapter 2</a>.</p>
        """
        let ch2Body = """
        <p>Low tide occurs forty minutes after sunrise.</p>
        <aside epub:type="footnote" id="fn1"><p>Measured at zero datum. <a href="one.xhtml#ref1">Return</a></p></aside>
        """
        let data = try buildEPUBData(
            identifier: "urn:reader:corpus:footnotes-links",
            title: "Footnotes & Links",
            language: "en",
            chapters: [
                EPUBChapter(id: "c1", href: "one.xhtml", title: "Chapter 1", bodyHTML: ch1Body),
                EPUBChapter(id: "c2", href: "two.xhtml", title: "Chapter 2", bodyHTML: ch2Body),
            ]
        )
        let parsed = try EPUBBook(data: data)
        let expect = CorpusExpectations(
            opens: true,
            pages: 2,
            toc: [CorpusTOCEntry("Chapter 1"), CorpusTOCEntry("Chapter 2")],
            text: [CorpusTextCheck(page: 1, contains: "estuary gauge")],
            quotes: [quote],
            links: [
                CorpusLink(page: 1, text: "Field note 1", target: "two.xhtml#fn1", resolves: true),
                CorpusLink(page: 1, text: "Chapter 2", target: "two.xhtml#top", resolves: true),
                CorpusLink(page: 2, text: "Return", target: "one.xhtml#ref1", resolves: true),
            ],
            rendition: CorpusRendition(language: "en")
        )
        try validateExpectations(expect, pages: parsed.bookText().pages.map(\.text), toc: parsed.toc.map { CorpusTOCEntry($0.title) }, id: "epub-footnotes-links")
        try builder.addSmallBook(
            id: "epub-footnotes-links",
            file: "small/footnotes-links.epub",
            format: .epub,
            tags: ["text-layer", "footnotes", "internal-links"],
            data: data,
            expect: expect
        )
    }

    // 8. Many images (24 SVGs)
    do {
        let quote = CorpusQuote(page: 1, quote: "tidal diagrams", prefix: "Twenty-four ", suffix: " illustrate the monthly cycle.")
        var extras: [(href: String, id: String, mediaType: String, data: Data)] = []
        var imageTags = ""
        var expectedImages: [CorpusImage] = []
        for idx in 1...24 {
            let href = "images/chart-\(idx).svg"
            extras.append((href, "img-\(idx)", "image/svg+xml", bytes(diagramSVG(idx))))
            imageTags += "<p><img src=\"\(href)\" alt=\"Tide chart \(idx)\"/></p>\n"
            expectedImages.append(CorpusImage(page: 1, src: href, exists: true))
        }
        let data = try buildEPUBData(
            identifier: "urn:reader:corpus:many-images",
            title: "Chart Compendium",
            language: "en",
            chapters: [
                EPUBChapter(id: "c1", href: "one.xhtml", title: "Charts", bodyHTML: "<p>\(quote.sentence)</p>\n\(imageTags)"),
                EPUBChapter(id: "c2", href: "two.xhtml", title: "Notes", bodyHTML: "<p>All twenty-four plates verified.</p>"),
            ],
            extraFiles: extras
        )
        let parsed = try EPUBBook(data: data)
        for img in expectedImages {
            try require(parsed.data(for: img.src) != nil, "epub-many-images: missing image \(img.src)")
        }
        let expect = CorpusExpectations(
            opens: true,
            pages: 2,
            toc: [CorpusTOCEntry("Charts"), CorpusTOCEntry("Notes")],
            text: [CorpusTextCheck(page: 1, contains: "tidal diagrams")],
            quotes: [quote],
            images: expectedImages,
            rendition: CorpusRendition(language: "en")
        )
        try validateExpectations(expect, pages: parsed.bookText().pages.map(\.text), toc: parsed.toc.map { CorpusTOCEntry($0.title) }, id: "epub-many-images")
        try builder.addSmallBook(
            id: "epub-many-images",
            file: "small/many-images.epub",
            format: .epub,
            tags: ["text-layer", "many-images"],
            data: data,
            expect: expect
        )
    }

    // 9 & 10. Broken EPUBs (broken ZIP & missing OPF)
    do {
        let missingOPF = try ZipArchive.write([
            ZipEntry(name: "mimetype", data: bytes("application/epub+zip")),
            ZipEntry(name: "META-INF/container.xml", data: bytes(containerXML)),
        ], compressed: false)
        let brokenZIP = Data(missingOPF.dropLast(22))

        do {
            _ = try ZipArchive.read(brokenZIP)
            throw Failure("epub-broken-zip: ZipArchive unexpectedly read truncated ZIP")
        } catch ZipError.signature {}

        _ = try ZipArchive.read(missingOPF)
        do {
            _ = try EPUBBook(data: missingOPF)
            throw Failure("epub-missing-opf: EPUBBook unexpectedly opened archive missing OPF")
        } catch let err as ReaderFailure {
            try require(String(describing: err).contains("OPS/book.opf"), "epub-missing-opf: unexpected error \(err)")
        }

        try builder.addSmallBook(
            id: "epub-broken-zip",
            file: "small/broken-zip.epub",
            format: .epub,
            tags: ["broken", "broken-zip"],
            data: brokenZIP,
            expect: .broken("invalid-zip")
        )
        try builder.addSmallBook(
            id: "epub-missing-opf",
            file: "small/missing-opf.epub",
            format: .epub,
            tags: ["broken", "missing-opf"],
            data: missingOPF,
            expect: .broken("missing-opf")
        )
    }

    // 11. Tier L: 400 chapters / ~5 MB EPUB (manifest entry; generated via --tier L)
    let largeEPUBExpect = CorpusExpectations(
        opens: true,
        pages: 400,
        toc: (1...400).map { CorpusTOCEntry("Chapter \($0)") },
        text: [
            CorpusTextCheck(page: 1, contains: "Expedition chronicle chapter 1"),
            CorpusTextCheck(page: 200, contains: "Mid-voyage chronicle chapter 200"),
            CorpusTextCheck(page: 400, contains: "Final chronicle chapter 400"),
        ],
        quotes: [
            CorpusQuote(page: 1, quote: "northern archipelago", prefix: "Expedition chronicle chapter 1 charts the ", suffix: " in winter."),
            CorpusQuote(page: 200, quote: "basalt lighthouse", prefix: "Mid-voyage chronicle chapter 200 sights the ", suffix: " through fog."),
            CorpusQuote(page: 400, quote: "southern anchorage", prefix: "Final chronicle chapter 400 reaches the ", suffix: " before dusk."),
        ],
        rendition: CorpusRendition(language: "en")
    )
    try builder.addGeneratedBook(
        id: "epub-400ch-5mb",
        file: "generated/chapters-400-5mb.epub",
        format: .epub,
        tier: .large,
        tags: ["text-layer", "epub3", "large", "400-chapters"],
        expect: largeEPUBExpect
    )
}

/// Generates `generated/chapters-400-5mb.epub` (~5.2 MB, 400 chapters) and validates with `EPUBBook`.
func generateLarge400ChapterEPUB(to destination: URL, expected: CorpusExpectations) throws {
    let chapterCount = 400
    var chapters: [EPUBChapter] = []
    chapters.reserveCapacity(chapterCount)

    let vocabulary = [
        "barometer", "channel", "drift", "estuary", "fathom", "gale", "headland", "inlet",
        "jetty", "kelp", "lagoon", "meridian", "nautical", "outcrop", "peninsula", "quay",
        "reef", "shoal", "tidewater", "undertow", "vessel", "wharf", "zenith", "current",
    ]

    for idx in 1...chapterCount {
        var paragraphs = ""
        if idx == 1 {
            paragraphs += "<p>Expedition chronicle chapter 1 charts the northern archipelago in winter.</p>\n"
        } else if idx == 200 {
            paragraphs += "<p>Mid-voyage chronicle chapter 200 sights the basalt lighthouse through fog.</p>\n"
        } else if idx == 400 {
            paragraphs += "<p>Final chronicle chapter 400 reaches the southern anchorage before dusk.</p>\n"
        } else {
            paragraphs += "<p>Expedition chronicle chapter \(idx) records coastal observations along transect \(idx).</p>\n"
        }
        // ~13.5 KB per chapter × 400 chapters ≈ 5.4 MB uncompressed (stored) EPUB.
        for para in 1...56 {
            let a = vocabulary[(idx * 3 + para) % vocabulary.count]
            let b = vocabulary[(idx * 5 + para * 2) % vocabulary.count]
            let c = vocabulary[(idx * 7 + para * 3) % vocabulary.count]
            paragraphs += "<p>Entry \(idx).\(para): The survey team recorded \(a) pressure, \(b) velocity, and \(c) clearance along sounding sector \((idx + para) % 97 + 1) while maintaining steady heading \(((idx * 17 + para * 11) % 360)) degrees across the coastal shelf and documenting every landmark.</p>\n"
        }
        chapters.append(EPUBChapter(
            id: "ch\(idx)",
            href: String(format: "ch-%03d.xhtml", idx),
            title: "Chapter \(idx)",
            bodyHTML: paragraphs
        ))
    }

    let data = try buildEPUBData(
        identifier: "urn:reader:corpus:chapters-400-5mb",
        title: "Four Hundred Chapters",
        language: "en",
        chapters: chapters,
        compressed: false
    )
    try require(data.count >= 5 * 1024 * 1024, "epub-400ch-5mb: generated size \(data.count) is below 5 MiB")
    let parsed = try EPUBBook(data: data)
    try validateExpectations(
        expected,
        pages: parsed.bookText().pages.map(\.text),
        toc: parsed.toc.map { CorpusTOCEntry($0.title) },
        id: "epub-400ch-5mb"
    )
    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: destination, options: .atomic)
}
