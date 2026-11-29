import Foundation
import PDFKit
import ReaderCore
import ReaderTestSupport

private let fixedTimestamp = "2000-01-01T12:00:00Z"

/// Adds the tier S `.reader` notes package (`small/notes/Survey.reader`) with every entry type,
/// paired with its own sibling `small/notes/Survey.pdf`.
func addReaderNotesPackage(_ builder: CorpusBuilder, surveyPDF: Data) throws {
    let sibling = try builder.putSmallFile("small/notes/Survey.pdf", surveyPDF)
    let directory = "small/notes/Survey.reader"
    let fingerprint = SHA256.fingerprint(surveyPDF)
    let pdfID = PDFIdentity.scan(surveyPDF)
    let identity = FrontMatter(kind: "notes", document: "Survey.pdf", fingerprint: fingerprint, pdfID: pdfID)
    var package = SidecarPackage.empty(identity: identity)

    package.notes.notes = [
        NoteEntry(
            id: "h_c1",
            page: 3,
            quote: "brown fox",
            prefix: "The quick ",
            suffix: " jumps",
            section: "Chapter 1",
            created: fixedTimestamp,
            body: "Linked passage note on the classic pangram."
        ),
        NoteEntry(
            id: "n_page",
            page: 4,
            quote: "",
            section: "Chapter 1",
            created: fixedTimestamp,
            body: "Standalone page note for follow-up survey."
        ),
        NoteEntry(
            id: "n_ai",
            page: 5,
            quote: "harbor beacon",
            prefix: "From the jetty the ",
            suffix: " blinked twice.",
            section: "Chapter 1",
            created: fixedTimestamp,
            ai: true,
            provider: "anthropic",
            body: "AI summary: the beacon marks the channel entrance."
        ),
    ]

    // Cover every highlight color 1...6 (sorted in canonical page, id order).
    package.highlights.highlights = [
        HighlightEntry(
            id: "h_c4", color: 4, page: 1, quote: "page 1",
            prefix: "Field journal ", suffix: ".", section: "Chapter 1"
        ),
        HighlightEntry(
            id: "h_c5", color: 5, page: 2, quote: "page 2",
            prefix: "Field journal ", suffix: ".", section: "Chapter 1"
        ),
        HighlightEntry(
            id: "h_c1", color: 1, page: 3, quote: "brown fox",
            prefix: "The quick ", suffix: " jumps", section: "Chapter 1",
            rects: [[102.0, 520.0, 168.0, 534.0]], noteID: "h_c1"
        ),
        HighlightEntry(
            id: "h_c2", color: 2, page: 5, quote: "harbor beacon",
            prefix: "From the jetty the ", suffix: " blinked twice.", section: "Chapter 1"
        ),
        HighlightEntry(
            id: "h_c6", color: 6, page: 6, quote: "page 6",
            prefix: "Field journal ", suffix: ".", section: "Chapter 2"
        ),
        HighlightEntry(
            id: "h_c3", color: 3, page: 8, quote: "copper compass",
            prefix: "Inside the oak box a ", suffix: " pointed north.", section: "Chapter 2"
        ),
    ]

    package.words.words = [
        WordEntry(
            id: "w_fox",
            word: "fox",
            definition: "A small wild canid with a bushy tail.",
            pronunciation: "/fɒks/",
            partOfSpeech: "noun",
            lookups: [
                LookupEntry(
                    id: "l_fox",
                    page: 3,
                    section: "Chapter 1",
                    quote: "fox",
                    prefix: "The quick brown ",
                    suffix: " jumps over the lazy dog.",
                    sentence: "The quick brown fox jumps over the lazy dog.",
                    date: fixedTimestamp
                ),
            ]
        ),
    ]

    package.marks.marks = [
        MarkEntry(
            id: "m_a",
            symbol: "a",
            scope: .local,
            position: ReadingPosition(
                page: 3,
                scrollY: 0.25,
                zoom: 1.0,
                section: "Chapter 1",
                quote: "brown fox",
                prefix: "The quick ",
                suffix: " jumps"
            ),
            bookFingerprint: fingerprint,
            documentTitle: "Survey",
            setAt: fixedTimestamp
        ),
    ]

    package.state = ViewState(
        page: 3,
        zoom: 1.0,
        fitMode: .fitWidth,
        rotations: ["2": 90],
        bookmarks: [Bookmark(id: "bm_ch2", page: 6, title: "Chapter 2", section: "Chapter 2")],
        lastHighlightColor: 3
    )

    // Write with the real ReaderCore SidecarPackage writer into a temporary folder, then record each file.
    let tempDir = FileManager.default.temporaryDirectory
        .resolvingSymlinksInPath()
        .appendingPathComponent("reader-notes-pkg-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: tempDir) }
    try package.write(to: tempDir.path, fs: LocalFileSystem())

    let memberNames = ["highlights.md", "marks.md", "notes.md", "state.json", "words.md"]
    for name in memberNames {
        let data = try Data(contentsOf: tempDir.appendingPathComponent(name))
        _ = try builder.putSmallFile("\(directory)/\(name)", data)
    }

    // Round-trip verify with ReaderCore's SidecarPackage reader.
    let pkgPath = builder.root.appendingPathComponent(directory).path
    let roundTrip = try SidecarPackage.read(from: pkgPath, fs: LocalFileSystem())
    try require(roundTrip == package, "\(directory): SidecarPackage round-trip mismatch")

    let expect = CorpusExpectations(
        opens: true,
        pages: 10,
        toc: [CorpusTOCEntry("Chapter 1"), CorpusTOCEntry("Chapter 2")],
        text: [CorpusTextCheck(page: 3, contains: "The quick brown fox")],
        quotes: [CorpusQuote(page: 3, quote: "brown fox", prefix: "The quick ", suffix: " jumps")],
        entries: CorpusEntryCounts(
            notes: 3,
            highlights: 6,
            words: 1,
            lookups: 1,
            marks: 1,
            bookmarks: 1,
            colors: [1, 2, 3, 4, 5, 6]
        )
    )
    try builder.addSmallPackage(
        id: "reader-all-entries",
        directory: directory,
        memberRelativePaths: memberNames,
        sibling: sibling,
        expect: expect
    )
}

/// Generates deterministic sidecar annotation packages with 0, 50, and 2,000 entries for each
/// text-bearing book whose file exists on disk, using `ReaderCore.SidecarPackage.write`.
func generateAnnotationPackages(
    manifest: CorpusManifest,
    paths: CorpusPaths
) throws -> Int {
    let fs = LocalFileSystem()
    var generatedCount = 0

    for book in manifest.books {
        guard book.expect.opens, book.format != .readerNotes else { continue }
        guard book.tags.contains("text-layer") else { continue }
        let bookURL = paths.url(for: book)
        guard FileManager.default.fileExists(atPath: bookURL.path) else { continue }

        // Avoid reading the 300 MB PDF wholly into RAM just for a hash; use streaming CorpusHash.
        let digest = try CorpusHash.sha256(of: bookURL)
        let fingerprint = "sha256:\(digest)"
        let pdfID: String?
        let epubID: String?
        if book.format == .pdf {
            let tailData = try readTail(of: bookURL, maxBytes: 65_536)
            pdfID = PDFIdentity.scan(tailData)
            epubID = nil
        } else if book.format == .epub {
            let data = try Data(contentsOf: bookURL)
            pdfID = nil
            epubID = try? EPUBBook(data: data).identifier
        } else {
            pdfID = nil
            epubID = nil
        }

        let seedAnchors = anchorsForBook(book)
        try require(!seedAnchors.isEmpty, "annotations(\(book.id)): book has no seed quotes")

        let identity = FrontMatter(
            kind: "notes",
            document: book.fileName,
            fingerprint: fingerprint,
            pdfID: pdfID,
            epubID: epubID
        )

        for count in manifest.annotationCounts {
            let package = makeAnnotationPackage(
                identity: identity,
                book: book,
                anchors: seedAnchors,
                entryCount: count
            )
            let dest = paths.annotationPackageURL(for: book, entryCount: count)
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try package.write(to: dest.path, fs: fs)

            // Verify every generated sidecar parses cleanly through ReaderCore.
            let parsed = try SidecarPackage.read(from: dest.path, fs: fs)
            let totalRead = parsed.highlights.highlights.count
                + parsed.notes.notes.count
                + parsed.words.words.reduce(0) { $0 + $1.lookups.count }
                + parsed.marks.marks.count
            try require(
                totalRead == count,
                "annotations(\(book.id)/\(count)): expected \(count) total entries after parse, got \(totalRead)"
            )
            try require(parsed == package, "annotations(\(book.id)/\(count)): round-trip mismatch")
            generatedCount += 1
        }
    }
    return generatedCount
}

private func readTail(of url: URL, maxBytes: Int) throws -> Data {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    let fileSize = try handle.seekToEnd()
    let start = fileSize > UInt64(maxBytes) ? fileSize - UInt64(maxBytes) : 0
    try handle.seek(toOffset: start)
    return try handle.readToEnd() ?? Data()
}

private func anchorsForBook(_ book: CorpusBook) -> [CorpusQuote] {
    if let quotes = book.expect.quotes, !quotes.isEmpty {
        return quotes
    }
    if let checks = book.expect.text, !checks.isEmpty {
        return checks.map { CorpusQuote(page: $0.page, quote: $0.contains, prefix: "", suffix: "") }
    }
    return []
}

private func makeAnnotationPackage(
    identity: FrontMatter,
    book: CorpusBook,
    anchors: [CorpusQuote],
    entryCount: Int
) -> SidecarPackage {
    var package = SidecarPackage.empty(identity: identity)
    guard entryCount > 0 else { return package }

    let markSymbols = Array("0123456789abcdefghijklmnopqrstuvwxyz")
    let markCount = min(markSymbols.count, max(1, entryCount / 20))
    let lookupCount = (entryCount * 10) / 100
    let noteCount = (entryCount * 25) / 100
    let highlightCount = entryCount - noteCount - lookupCount - markCount

    let pageLimit = max(1, book.expect.pages ?? 1)
    let isPDF = book.format == .pdf

    var highlights: [HighlightEntry] = []
    highlights.reserveCapacity(highlightCount)
    var notes: [NoteEntry] = []
    notes.reserveCapacity(noteCount)

    for i in 0..<highlightCount {
        let anchor = anchors[i % anchors.count]
        let color = (i % 6) + 1
        let id = String(format: "h_%04d", i + 1)
        let page = isPDF ? min(pageLimit, anchor.page) : nil
        let cfi = isPDF ? nil : syntheticLocation(format: book.format, page: anchor.page, offset: i)
        let linkedNote = i < noteCount
        highlights.append(HighlightEntry(
            id: id,
            color: color,
            page: page,
            cfi: cfi,
            quote: anchor.quote,
            prefix: anchor.prefix,
            suffix: anchor.suffix,
            section: "Section \(anchor.page)",
            noteID: linkedNote ? id : nil
        ))
        if linkedNote {
            notes.append(NoteEntry(
                id: id,
                page: page,
                cfi: cfi,
                quote: anchor.quote,
                prefix: anchor.prefix,
                suffix: anchor.suffix,
                section: "Section \(anchor.page)",
                created: fixedTimestamp,
                body: "Note \(i + 1) on \(anchor.quote)."
            ))
        }
    }

    var lookups: [LookupEntry] = []
    lookups.reserveCapacity(lookupCount)
    let baseAnchor = anchors[0]
    let wordToken = baseAnchor.quote.split(separator: " ").first.map(String.init) ?? baseAnchor.quote
    for i in 0..<lookupCount {
        let anchor = anchors[i % anchors.count]
        let page = isPDF ? min(pageLimit, anchor.page) : nil
        let cfi = isPDF ? nil : syntheticLocation(format: book.format, page: anchor.page, offset: i)
        lookups.append(LookupEntry(
            id: String(format: "l_%04d", i + 1),
            page: page,
            cfi: cfi,
            section: "Section \(anchor.page)",
            quote: anchor.quote,
            prefix: anchor.prefix,
            suffix: anchor.suffix,
            sentence: anchor.sentence,
            date: fixedTimestamp
        ))
    }
    if !lookups.isEmpty {
        let normalizedID = "w_" + wordToken.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        package.words.words = [
            WordEntry(
                id: normalizedID,
                word: wordToken,
                definition: "Deterministic test lexicon entry.",
                lookups: lookups
            ),
        ]
    }

    // Local marks use unique digits/lowercase letters in sorted ASCII order.
    var marks: [MarkEntry] = []
    marks.reserveCapacity(markCount)
    for i in 0..<markCount {
        let anchor = anchors[i % anchors.count]
        let symbol = String(markSymbols[i])
        let page = isPDF ? min(pageLimit, anchor.page) : nil
        let cfi = isPDF ? nil : syntheticLocation(format: book.format, page: anchor.page, offset: i)
        marks.append(MarkEntry(
            id: String(format: "m_%04d", i + 1),
            symbol: symbol,
            scope: .local,
            position: ReadingPosition(
                page: page,
                cfi: cfi,
                section: "Section \(anchor.page)",
                quote: anchor.quote,
                prefix: anchor.prefix,
                suffix: anchor.suffix
            ),
            bookFingerprint: identity.fingerprint,
            documentTitle: book.id,
            setAt: fixedTimestamp
        ))
    }

    package.highlights.highlights = highlights.sorted { lhs, rhs in
        let lp = lhs.page ?? Int.max
        let rp = rhs.page ?? Int.max
        return lp != rp ? lp < rp : lhs.id < rhs.id
    }
    package.notes.notes = notes.sorted { lhs, rhs in
        let lp = lhs.page ?? Int.max
        let rp = rhs.page ?? Int.max
        return lp != rp ? lp < rp : lhs.id < rhs.id
    }
    package.marks.marks = marks.sorted { $0.symbol < $1.symbol }
    package.state = ViewState(
        page: 1,
        bookmarks: [Bookmark(id: "bm_1", page: 1, title: "Start")],
        lastHighlightColor: ((highlightCount - 1) % 6) + 1
    )
    return package
}

private func syntheticLocation(format: CorpusFormat, page: Int, offset: Int) -> String {
    let index = max(0, page - 1)
    switch format {
    case .epub:
        return EPUBCFI.make(spineIndex: index, start: offset, end: offset + 8).value
    case .markdown:
        return MarkdownAnchor.make(sectionIndex: index, anchorID: "section-\(page)", start: offset, end: offset + 8).rawValue
    case .pdf, .readerNotes:
        return "page=\(page)"
    }
}
