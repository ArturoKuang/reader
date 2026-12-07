import Foundation
import PDFKit
import ReaderCore
import ReaderSync
import ReaderTestSupport

struct BenchFailure: Error, CustomStringConvertible {
    var message: String
    init(_ message: String) { self.message = message }
    var description: String { message }
}

/// Lazily loads real corpus books and derived inputs through `CorpusManifest` and `CorpusPaths`.
final class CorpusBenchFixtures {
    let repoRoot: URL
    let paths: CorpusPaths
    let manifest: CorpusManifest
    let scratchRoot: URL
    private(set) var touchedBookURLs: [URL] = []

    private var pdfDataCache: [String: Data] = [:]
    private var epubDataCache: [String: Data] = [:]
    private var epubBookCache: [String: EPUBBook] = [:]
    private var markdownSourceCache: [String: String] = [:]
    private var markdownModelCache: [String: MarkdownDocumentModel] = [:]
    private var bookTextCache: [String: BookText] = [:]
    private var textCorpusCache: [String: TextCorpus] = [:]
    private var sidecarCache: [String: SidecarPackage] = [:]

    init(repoRoot: URL, generatedRoot: URL? = nil, scratchRoot: URL) throws {
        self.repoRoot = repoRoot
        self.paths = CorpusPaths(repoRoot: repoRoot, generatedRoot: generatedRoot)
        self.manifest = try paths.loadManifest()
        self.scratchRoot = scratchRoot
        try FileManager.default.createDirectory(at: scratchRoot, withIntermediateDirectories: true)
    }

    func book(id: String) throws -> CorpusBook {
        guard let found = manifest.book(id: id) else {
            throw BenchFailure("Corpus manifest does not contain book '\(id)'")
        }
        return found
    }

    func bookURL(for book: CorpusBook) throws -> URL {
        let url = paths.url(for: book)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw BenchFailure(
                "Missing corpus book '\(book.id)' at \(url.path). Run `Scripts/make-corpus.swift --tier L` first."
            )
        }
        if !touchedBookURLs.contains(url) {
            touchedBookURLs.append(url)
        }
        return url
    }

    func hasBookOnDisk(id: String) -> Bool {
        guard let book = manifest.book(id: id) else { return false }
        return FileManager.default.fileExists(atPath: paths.url(for: book).path)
    }

    func rawData(for book: CorpusBook) throws -> Data {
        if let cached = pdfDataCache[book.id] ?? epubDataCache[book.id] {
            return cached
        }
        let url = try bookURL(for: book)
        let data = try Data(contentsOf: url)
        if book.format == .pdf {
            pdfDataCache[book.id] = data
        } else if book.format == .epub {
            epubDataCache[book.id] = data
        }
        return data
    }

    func epubBook(for book: CorpusBook) throws -> EPUBBook {
        if let cached = epubBookCache[book.id] {
            return cached
        }
        let data = try rawData(for: book)
        let parsed = try EPUBBook(data: data)
        epubBookCache[book.id] = parsed
        return parsed
    }

    func markdownSource(for book: CorpusBook) throws -> String {
        if let cached = markdownSourceCache[book.id] {
            return cached
        }
        let url = try bookURL(for: book)
        let source = try String(contentsOf: url, encoding: .utf8)
        markdownSourceCache[book.id] = source
        return source
    }

    func markdownModel(for book: CorpusBook) throws -> MarkdownDocumentModel {
        if let cached = markdownModelCache[book.id] {
            return cached
        }
        let source = try markdownSource(for: book)
        let model = MarkdownParser.parse(source: source, fileName: book.fileName)
        markdownModelCache[book.id] = model
        return model
    }

    func extractBookText(for book: CorpusBook) throws -> BookText {
        switch book.format {
        case .pdf:
            let data = try rawData(for: book)
            return try Self.extractPDFBookText(data: data, title: book.id)
        case .epub:
            return try epubBook(for: book).bookText()
        case .markdown:
            return try markdownModel(for: book).bookText()
        case .readerNotes:
            throw BenchFailure("bookText extraction is not applicable to .reader package '\(book.id)'")
        }
    }

    func cachedBookText(for book: CorpusBook) throws -> BookText {
        if let cached = bookTextCache[book.id] {
            return cached
        }
        let text = try extractBookText(for: book)
        bookTextCache[book.id] = text
        return text
    }

    func textCorpus(for book: CorpusBook) throws -> TextCorpus {
        if let cached = textCorpusCache[book.id] {
            return cached
        }
        let corpus: TextCorpus
        switch book.format {
        case .pdf:
            corpus = try cachedBookText(for: book).corpus()
        case .epub:
            corpus = try epubBook(for: book).textCorpus()
        case .markdown:
            corpus = try markdownModel(for: book).textCorpus()
        case .readerNotes:
            throw BenchFailure("TextCorpus is not applicable to .reader package '\(book.id)'")
        }
        textCorpusCache[book.id] = corpus
        return corpus
    }

    func prepareBookTextCache(for book: CorpusBook) throws -> (caches: String, fingerprint: String) {
        let cachesURL = scratchRoot.appendingPathComponent("booktext-cache", isDirectory: true)
        let text = try cachedBookText(for: book)
        let fingerprint = "sha256:bench-\(book.id)"
        let fs = LocalFileSystem()
        if BookTextCache.load(caches: cachesURL.path, fingerprint: fingerprint, fs: fs) == nil {
            try BookTextCache.save(text, caches: cachesURL.path, fingerprint: fingerprint, fs: fs)
        }
        return (cachesURL.path, fingerprint)
    }

    func annotationPackageURL(for book: CorpusBook, entryCount: Int) throws -> URL {
        let url = paths.annotationPackageURL(for: book, entryCount: entryCount)
        if FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        throw BenchFailure(
            "Missing \(entryCount)-entry annotation package for '\(book.id)' at \(url.path). " +
            "Run `Scripts/make-corpus.swift --tier L` or `--annotations` first."
        )
    }

    func annotationPackage(for book: CorpusBook, entryCount: Int) throws -> SidecarPackage {
        let key = "\(book.id)#\(entryCount)"
        if let cached = sidecarCache[key] {
            return cached
        }
        let url = try annotationPackageURL(for: book, entryCount: entryCount)
        let pkg = try SidecarPackage.read(from: url.path, fs: LocalFileSystem())
        sidecarCache[key] = pkg
        return pkg
    }

    func codeBlocks(for book: CorpusBook) throws -> [(code: String, language: String?)] {
        let model = try markdownModel(for: book)
        var blocks: [(String, String?)] = []
        func walk(_ list: [MarkdownBlock]) {
            for block in list {
                switch block {
                case .code(let lang, let text):
                    blocks.append((text, lang))
                case .blockquote(let inner):
                    walk(inner)
                case .callout(_, _, _, let inner):
                    walk(inner)
                case .list(_, _, _, let items):
                    for item in items { walk(item.blocks) }
                default:
                    break
                }
            }
        }
        for section in model.sections {
            walk(section.blocks)
        }
        return blocks
    }

    func mathExpressions(for book: CorpusBook) throws -> [(tex: String, display: Bool)] {
        let model = try markdownModel(for: book)
        var items: [(String, Bool)] = []
        func walkInlines(_ inlines: [MarkdownInline]) {
            for inline in inlines {
                switch inline {
                case .math(let tex, let display):
                    items.append((tex, display))
                case .emphasis(let children), .strong(let children),
                     .strikethrough(let children), .link(let children, _, _):
                    walkInlines(children)
                default:
                    break
                }
            }
        }
        func walkBlocks(_ list: [MarkdownBlock]) {
            for block in list {
                switch block {
                case .math(let tex):
                    items.append((tex, true))
                case .heading(_, _, let content), .paragraph(let content):
                    walkInlines(content)
                case .blockquote(let inner):
                    walkBlocks(inner)
                case .callout(_, let title, _, let inner):
                    walkInlines(title)
                    walkBlocks(inner)
                case .list(_, _, _, let listItems):
                    for item in listItems { walkBlocks(item.blocks) }
                case .table(_, let header, let rows):
                    for cell in header { walkInlines(cell) }
                    for row in rows {
                        for cell in row { walkInlines(cell) }
                    }
                default:
                    break
                }
            }
        }
        for section in model.sections {
            walkBlocks(section.blocks)
        }
        return items
    }

    static func makeVaultSyncFixture(
        blockCount: Int,
        pendingEditCount: Int
    ) -> (baseline: String, newDisk: String, annotations: [Annotation]) {
        var initialParts: [String] = []
        var newDiskParts: [String] = []
        var annotations: [Annotation] = []
        initialParts.reserveCapacity(blockCount * 2 + 1)
        newDiskParts.reserveCapacity(blockCount * 2 + 1)
        annotations.reserveCapacity(blockCount)
        initialParts.append("# Vault Benchmark Notes\n\nHand-written opening reflection.\n")
        newDiskParts.append("# Vault Benchmark Notes\n\nHand-written opening reflection (edited externally).\n")

        let editStride = max(1, blockCount / max(1, pendingEditCount))
        var pendingAdded = 0

        for i in 1...blockCount {
            let id = String(format: "b_%04d", i)
            let quote = "Highlighted passage \(i) from survey log."
            let baseBody = "Reader note \(i)."
            let h = HighlightEntry(id: id, color: (i % 6) + 1, page: i, quote: quote)
            let baseBlock = VaultNoteBlock(id: id, quote: quote, body: baseBody, color: h.color, link: ReaderLink(path: "/book.pdf", location: "page=\(i)", id: id))
            let renderedBase = OwnedBlocks.render(id: id, body: baseBlock.markdown())
            initialParts.append(renderedBase)

            let userNote = "Hand-written margin thought after block \(i)."
            initialParts.append(userNote)

            var readerBody = baseBody
            if pendingAdded < pendingEditCount && ((i - 1) % editStride == 0) {
                pendingAdded += 1
                readerBody = baseBody + " Updated in Reader."
                if pendingAdded % 4 == 0 {
                    let diskBlock = VaultNoteBlock(id: id, quote: quote, body: baseBody + " Edited externally in Obsidian.", color: h.color, link: baseBlock.link)
                    newDiskParts.append(OwnedBlocks.render(id: id, body: diskBlock.markdown()))
                } else {
                    newDiskParts.append(renderedBase)
                }
            } else if i % 10 == 0 {
                let diskBlock = VaultNoteBlock(id: id, quote: quote, body: baseBody + " Refined in Obsidian.", color: h.color, link: baseBlock.link)
                newDiskParts.append(OwnedBlocks.render(id: id, body: diskBlock.markdown()))
            } else {
                newDiskParts.append(renderedBase)
            }
            annotations.append(Annotation(highlight: h, note: NoteEntry(id: id, page: i, quote: quote, body: readerBody)))
            newDiskParts.append(userNote)
        }

        let initialDisk = initialParts.joined(separator: "\n\n") + "\n"
        let newDisk = newDiskParts.joined(separator: "\n\n") + "\n"
        return (initialDisk, newDisk, annotations)
    }

    static func makeOutboxItems(count: Int) -> [OutboxItem] {
        var items: [OutboxItem] = []
        items.reserveCapacity(count)
        let payload = Data("{\"quote\":\"northern archipelago\",\"color\":2,\"page\":12}".utf8)
        let kinds: [RecordKind] = [.highlight, .note, .word, .lookup]
        for i in 0..<count {
            let kind = kinds[i % kinds.count]
            items.append(OutboxItem(
                changeId: String(format: "chg_%06d", i),
                batchId: String(format: "batch_%03d", i / 100),
                bookId: "book_bench_001",
                kind: kind,
                recordId: String(format: "rec_%06d", i),
                baseVersion: 1,
                deleted: false,
                payloadJSON: payload,
                clientTime: "2026-11-28T00:00:00Z"
            ))
        }
        return items
    }

    static func extractPDFBookText(data: Data, title: String) throws -> BookText {
        guard let document = PDFDocument(data: data) else {
            throw BenchFailure("PDFKit failed to open PDF '\(title)'")
        }
        var pages: [BookPage] = []
        pages.reserveCapacity(document.pageCount)
        for index in 0..<document.pageCount {
            let string = document.page(at: index)?.string ?? ""
            pages.append(BookPage(marker: "p. \(index + 1)", section: nil, text: string, page: index + 1))
        }
        return BookText(title: title, pages: pages)
    }
}
