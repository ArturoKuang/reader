import Foundation
import ReaderBenchCore
import ReaderCore
import ReaderSync
import ReaderTestSupport

struct BenchmarkCase {
    var id: String
    var family: BenchmarkFamily
    var tier: String
    var input: String
    var config: BenchRunConfig
    /// Expensive multi-minute cases run only with `--full` or explicit `--only` (spec §11).
    var fullOnly: Bool = false
    var prepare: (CorpusBenchFixtures) throws -> () throws -> Void
}

/// Builds the full registry of spec §7.8 core benchmarks for tier L (default) or tier S (fast mode).
enum CoreBenchmarks {
    static func cases(
        tier: String,
        fixtures: CorpusBenchFixtures,
        include300MB: Bool
    ) -> [BenchmarkCase] {
        if tier.uppercased() == "S" {
            return tierSCases()
        }
        return tierLCases(fixtures: fixtures, include300MB: include300MB)
    }

    private static func tierLCases(
        fixtures: CorpusBenchFixtures,
        include300MB: Bool
    ) -> [BenchmarkCase] {
        var list: [BenchmarkCase] = []

        // 1. fingerprint (SHA-256 of whole book)
        list.append(BenchmarkCase(
            id: "fingerprint.pdf-1200p",
            family: .fingerprint,
            tier: "L",
            input: "pdf-1200p",
            config: .standard
        ) { fx in
            let book = try fx.book(id: "pdf-1200p")
            let url = try fx.bookURL(for: book)
            return {
                let hex = try SHA256.hex(fileAt: url)
                blackHole(hex)
            }
        })

        if include300MB || fixtures.hasBookOnDisk(id: "pdf-300mb") {
            list.append(BenchmarkCase(
                id: "fingerprint.pdf-300mb",
                family: .fingerprint,
                tier: "L",
                input: "pdf-300mb",
                config: .heavy,
                fullOnly: !include300MB
            ) { fx in
                let book = try fx.book(id: "pdf-300mb")
                let url = try fx.bookURL(for: book)
                return {
                    let hex = try SHA256.hex(fileAt: url)
                    blackHole(hex)
                }
            })
        }

        // 2. zip.extract
        list.append(BenchmarkCase(
            id: "zip.extract.epub-400ch-5mb",
            family: .zipExtract,
            tier: "L",
            input: "epub-400ch-5mb",
            config: .standard
        ) { fx in
            let book = try fx.book(id: "epub-400ch-5mb")
            let data = try fx.rawData(for: book)
            return {
                let entries = try ZipArchive.read(data)
                blackHole(entries.count)
            }
        })

        // 3. epub.parse
        list.append(BenchmarkCase(
            id: "epub.parse.epub-400ch-5mb",
            family: .epubParse,
            tier: "L",
            input: "epub-400ch-5mb",
            config: .standard
        ) { fx in
            let book = try fx.book(id: "epub-400ch-5mb")
            let data = try fx.rawData(for: book)
            return {
                let parsed = try EPUBBook(data: data)
                blackHole(parsed.spine.count)
            }
        })

        // 4. bookText.extract
        let tierLBooks = ["pdf-1200p", "epub-400ch-5mb", "markdown-50k-lines"]
        for bookID in tierLBooks {
            list.append(BenchmarkCase(
                id: "bookText.extract.\(bookID)",
                family: .bookTextExtract,
                tier: "L",
                input: bookID,
                config: bookID == "pdf-1200p" ? .heavy : .standard
            ) { fx in
                let book = try fx.book(id: bookID)
                switch book.format {
                case .pdf:
                    let data = try fx.rawData(for: book)
                    return {
                        let text = try CorpusBenchFixtures.extractPDFBookText(data: data, title: book.id)
                        blackHole(text.pages.count)
                    }
                case .epub:
                    let epub = try fx.epubBook(for: book)
                    return {
                        let text = epub.bookText()
                        blackHole(text.pages.count)
                    }
                case .markdown:
                    let model = try fx.markdownModel(for: book)
                    return {
                        let text = model.bookText()
                        blackHole(text.pages.count)
                    }
                case .readerNotes:
                    throw BenchFailure("Unsupported bookText.extract book \(bookID)")
                }
            })
        }

        // 5. bookText.cacheLoad
        for bookID in tierLBooks {
            list.append(BenchmarkCase(
                id: "bookText.cacheLoad.\(bookID)",
                family: .bookTextCacheLoad,
                tier: "L",
                input: bookID,
                config: .standard
            ) { fx in
                let book = try fx.book(id: bookID)
                let (caches, fingerprint) = try fx.prepareBookTextCache(for: book)
                let fs = LocalFileSystem()
                return {
                    let loaded = BookTextCache.load(caches: caches, fingerprint: fingerprint, fs: fs)
                    blackHole(loaded?.pages.count ?? 0)
                }
            })
        }

        // 6. reanchor.apply (most important benchmark!)
        for bookID in tierLBooks {
            for entryCount in [50, 2000] {
                let isVerySlow = (entryCount >= 2000 && bookID != "pdf-1200p")
                let cfg: BenchRunConfig
                if isVerySlow {
                    cfg = .veryHeavy
                } else if entryCount >= 2000 || bookID == "epub-400ch-5mb" {
                    cfg = .heavy
                } else {
                    cfg = .standard
                }
                list.append(BenchmarkCase(
                    id: "reanchor.apply.\(bookID).\(entryCount)",
                    family: .reanchorApply,
                    tier: "L",
                    input: "\(bookID) × \(entryCount) entries",
                    config: cfg,
                    fullOnly: isVerySlow
                ) { fx in
                    let book = try fx.book(id: bookID)
                    let corpus = try fx.textCorpus(for: book)
                    let template = try fx.annotationPackage(for: book, entryCount: entryCount)
                    return {
                        var copy = template
                        let report = Reanchorer.apply(package: &copy, corpus: corpus)
                        blackHole(report.unresolvedIDs.count)
                    }
                })
            }
        }

        // 7. markdown.parse
        list.append(BenchmarkCase(
            id: "markdown.parse.markdown-50k-lines",
            family: .markdownParse,
            tier: "L",
            input: "markdown-50k-lines",
            config: .heavy
        ) { fx in
            let book = try fx.book(id: "markdown-50k-lines")
            let source = try fx.markdownSource(for: book)
            return {
                let model = MarkdownParser.parse(source: source, fileName: book.fileName)
                blackHole(model.sections.count)
            }
        })

        // 8. markdown.render
        list.append(BenchmarkCase(
            id: "markdown.render.markdown-50k-lines",
            family: .markdownRender,
            tier: "L",
            input: "markdown-50k-lines",
            config: .heavy
        ) { fx in
            let book = try fx.book(id: "markdown-50k-lines")
            let model = try fx.markdownModel(for: book)
            let docDir = try fx.bookURL(for: book).deletingLastPathComponent().path
            let options = MarkdownRenderOptions(documentDirectory: docDir)
            return {
                let html = MarkdownHTMLRenderer.renderDocumentHTML(model, options: options, injectedScript: "")
                blackHole(html.utf8.count)
            }
        })

        // 9. syntax.highlight
        list.append(BenchmarkCase(
            id: "syntax.highlight.markdown-50k-lines",
            family: .syntaxHighlight,
            tier: "L",
            input: "markdown-50k-lines",
            config: .standard
        ) { fx in
            let book = try fx.book(id: "markdown-50k-lines")
            let blocks = try fx.codeBlocks(for: book)
            return {
                var total = 0
                for block in blocks {
                    total += SyntaxHighlighter.highlight(code: block.code, language: block.language).utf8.count
                }
                blackHole(total)
            }
        })

        // 10. latex.render
        list.append(BenchmarkCase(
            id: "latex.render.markdown-50k-lines",
            family: .latexRender,
            tier: "L",
            input: "markdown-50k-lines",
            config: .standard
        ) { fx in
            let book = try fx.book(id: "markdown-50k-lines")
            let expressions = try fx.mathExpressions(for: book)
            return {
                var total = 0
                for expr in expressions {
                    total += LaTeXMathRenderer.render(expr.tex, display: expr.display).mathML.utf8.count
                }
                blackHole(total)
            }
        })

        // 11. sidecar.parse
        list.append(BenchmarkCase(
            id: "sidecar.parse.2000",
            family: .sidecarParse,
            tier: "L",
            input: "pdf-1200p/2000.reader",
            config: .standard
        ) { fx in
            let book = try fx.book(id: "pdf-1200p")
            let dir = try fx.annotationPackageURL(for: book, entryCount: 2000)
            let fs = LocalFileSystem()
            return {
                let pkg = try SidecarPackage.read(from: dir.path, fs: fs)
                blackHole(pkg.highlights.highlights.count)
            }
        })

        // 12. sidecar.write
        list.append(BenchmarkCase(
            id: "sidecar.write.2000",
            family: .sidecarWrite,
            tier: "L",
            input: "pdf-1200p/2000.reader",
            config: .standard
        ) { fx in
            let book = try fx.book(id: "pdf-1200p")
            let pkg = try fx.annotationPackage(for: book, entryCount: 2000)
            let outDir = fx.scratchRoot.appendingPathComponent("sidecar-write-2000.reader", isDirectory: true)
            let fs = LocalFileSystem()
            return {
                try pkg.write(to: outDir.path, fs: fs)
                blackHole(outDir.path.count)
            }
        })

        // 13. vault.sync
        list.append(BenchmarkCase(
            id: "vault.sync.2000",
            family: .vaultSync,
            tier: "L",
            input: "2,000 owned blocks + user prose (25 pending edits)",
            config: .heavy
        ) { _ in
            let (baseline, newDisk, annotations) = CorpusBenchFixtures.makeVaultSyncFixture(
                blockCount: 2_000,
                pendingEditCount: 25
            )
            return {
                let (merged, conflicts) = VaultAnnotationSync.merge(baseline: baseline, disk: newDisk, bookPath: "/book.pdf", annotations: annotations)
                blackHole(merged.utf8.count &+ conflicts.count)
            }
        })

        // 14. tts.plan
        list.append(BenchmarkCase(
            id: "tts.plan.epub-400ch-5mb",
            family: .ttsPlan,
            tier: "L",
            input: "epub-400ch-5mb",
            config: .heavy
        ) { fx in
            let book = try fx.book(id: "epub-400ch-5mb")
            let epub = try fx.epubBook(for: book)
            return {
                let chapters = TTSTextPlanner.planEPUB(epub)
                blackHole(chapters.count)
            }
        })

        // 15. sync.outbox
        list.append(BenchmarkCase(
            id: "sync.outbox.10000",
            family: .syncOutbox,
            tier: "L",
            input: "10,000 outbox records",
            config: .heavy
        ) { fx in
            let items = CorpusBenchFixtures.makeOutboxItems(count: 10_000)
            let changeIDs = items.map(\.changeId)
            let dbDir = fx.scratchRoot.appendingPathComponent("sync-outbox-10000", isDirectory: true)
            return {
                if FileManager.default.fileExists(atPath: dbDir.path) {
                    try FileManager.default.removeItem(at: dbDir)
                }
                let store = try SyncStore(directory: dbDir)
                try store.inTransaction {
                    for item in items {
                        store.enqueue(item)
                    }
                }
                let queued = store.outbox()
                store.removeOutbox(changeIds: changeIDs)
                blackHole(queued.count &+ store.outboxCount())
            }
        })

        return list
    }

    private static func tierSCases() -> [BenchmarkCase] {
        var list: [BenchmarkCase] = []

        list.append(BenchmarkCase(
            id: "fingerprint.pdf-text-10p",
            family: .fingerprint,
            tier: "S",
            input: "pdf-text-10p",
            config: .standard
        ) { fx in
            let book = try fx.book(id: "pdf-text-10p")
            let url = try fx.bookURL(for: book)
            return { blackHole(try SHA256.hex(fileAt: url)) }
        })

        list.append(BenchmarkCase(
            id: "zip.extract.epub-many-images",
            family: .zipExtract,
            tier: "S",
            input: "epub-many-images",
            config: .standard
        ) { fx in
            let book = try fx.book(id: "epub-many-images")
            let data = try fx.rawData(for: book)
            return { blackHole(try ZipArchive.read(data).count) }
        })

        list.append(BenchmarkCase(
            id: "epub.parse.epub-v3-nav",
            family: .epubParse,
            tier: "S",
            input: "epub-v3-nav",
            config: .standard
        ) { fx in
            let book = try fx.book(id: "epub-v3-nav")
            let data = try fx.rawData(for: book)
            return { blackHole(try EPUBBook(data: data).spine.count) }
        })

        for bookID in ["pdf-text-10p", "epub-v3-nav", "markdown-journal"] {
            list.append(BenchmarkCase(
                id: "bookText.extract.\(bookID)",
                family: .bookTextExtract,
                tier: "S",
                input: bookID,
                config: .standard
            ) { fx in
                let book = try fx.book(id: bookID)
                switch book.format {
                case .pdf:
                    let data = try fx.rawData(for: book)
                    return { blackHole(try CorpusBenchFixtures.extractPDFBookText(data: data, title: book.id).pages.count) }
                case .epub:
                    let epub = try fx.epubBook(for: book)
                    return { blackHole(epub.bookText().pages.count) }
                case .markdown:
                    let model = try fx.markdownModel(for: book)
                    return { blackHole(model.bookText().pages.count) }
                case .readerNotes:
                    throw BenchFailure("Unsupported bookText.extract book \(bookID)")
                }
            })

            list.append(BenchmarkCase(
                id: "bookText.cacheLoad.\(bookID)",
                family: .bookTextCacheLoad,
                tier: "S",
                input: bookID,
                config: .standard
            ) { fx in
                let book = try fx.book(id: bookID)
                let (caches, fingerprint) = try fx.prepareBookTextCache(for: book)
                let fs = LocalFileSystem()
                return { blackHole(BookTextCache.load(caches: caches, fingerprint: fingerprint, fs: fs)?.pages.count ?? 0) }
            })

            list.append(BenchmarkCase(
                id: "reanchor.apply.\(bookID).50",
                family: .reanchorApply,
                tier: "S",
                input: "\(bookID) × 50 entries",
                config: .standard
            ) { fx in
                let book = try fx.book(id: bookID)
                let corpus = try fx.textCorpus(for: book)
                let template: SidecarPackage
                if FileManager.default.fileExists(atPath: fx.paths.annotationPackageURL(for: book, entryCount: 50).path) {
                    template = try fx.annotationPackage(for: book, entryCount: 50)
                } else {
                    template = makeSyntheticPackage(for: book, count: 50)
                }
                return {
                    var copy = template
                    blackHole(Reanchorer.apply(package: &copy, corpus: corpus).unresolvedIDs.count)
                }
            })
        }

        list.append(BenchmarkCase(
            id: "markdown.parse.markdown-journal",
            family: .markdownParse,
            tier: "S",
            input: "markdown-journal",
            config: .standard
        ) { fx in
            let book = try fx.book(id: "markdown-journal")
            let source = try fx.markdownSource(for: book)
            return { blackHole(MarkdownParser.parse(source: source, fileName: book.fileName).sections.count) }
        })

        list.append(BenchmarkCase(
            id: "markdown.render.markdown-journal",
            family: .markdownRender,
            tier: "S",
            input: "markdown-journal",
            config: .standard
        ) { fx in
            let book = try fx.book(id: "markdown-journal")
            let model = try fx.markdownModel(for: book)
            let docDir = try fx.bookURL(for: book).deletingLastPathComponent().path
            let options = MarkdownRenderOptions(documentDirectory: docDir)
            return { blackHole(MarkdownHTMLRenderer.renderDocumentHTML(model, options: options, injectedScript: "").utf8.count) }
        })

        list.append(BenchmarkCase(
            id: "syntax.highlight.markdown-languages",
            family: .syntaxHighlight,
            tier: "S",
            input: "markdown-languages",
            config: .standard
        ) { fx in
            let book = try fx.book(id: "markdown-languages")
            let blocks = try fx.codeBlocks(for: book)
            return {
                var total = 0
                for block in blocks {
                    total += SyntaxHighlighter.highlight(code: block.code, language: block.language).utf8.count
                }
                blackHole(total)
            }
        })

        list.append(BenchmarkCase(
            id: "latex.render.markdown-journal",
            family: .latexRender,
            tier: "S",
            input: "markdown-journal",
            config: .standard
        ) { fx in
            let book = try fx.book(id: "markdown-journal")
            let expressions = try fx.mathExpressions(for: book)
            return {
                var total = 0
                for expr in expressions {
                    total += LaTeXMathRenderer.render(expr.tex, display: expr.display).mathML.utf8.count
                }
                blackHole(total)
            }
        })

        list.append(BenchmarkCase(
            id: "sidecar.parse.survey",
            family: .sidecarParse,
            tier: "S",
            input: "reader-all-entries",
            config: .standard
        ) { fx in
            let book = try fx.book(id: "reader-all-entries")
            let dir = try fx.bookURL(for: book)
            let fs = LocalFileSystem()
            return { blackHole(try SidecarPackage.read(from: dir.path, fs: fs).highlights.highlights.count) }
        })

        list.append(BenchmarkCase(
            id: "sidecar.write.survey",
            family: .sidecarWrite,
            tier: "S",
            input: "reader-all-entries",
            config: .standard
        ) { fx in
            let book = try fx.book(id: "reader-all-entries")
            let dir = try fx.bookURL(for: book)
            let fs = LocalFileSystem()
            let pkg = try SidecarPackage.read(from: dir.path, fs: fs)
            let outDir = fx.scratchRoot.appendingPathComponent("sidecar-write-survey.reader", isDirectory: true)
            return {
                try pkg.write(to: outDir.path, fs: fs)
                blackHole(outDir.path.count)
            }
        })

        list.append(BenchmarkCase(
            id: "vault.sync.50",
            family: .vaultSync,
            tier: "S",
            input: "50 owned blocks + user prose (20 pending edits)",
            config: .standard
        ) { _ in
            let (baseline, newDisk, annotations) = CorpusBenchFixtures.makeVaultSyncFixture(blockCount: 50, pendingEditCount: 20)
            return {
                let (merged, conflicts) = VaultAnnotationSync.merge(baseline: baseline, disk: newDisk, bookPath: "/book.pdf", annotations: annotations)
                blackHole(merged.utf8.count &+ conflicts.count)
            }
        })

        list.append(BenchmarkCase(
            id: "tts.plan.epub-v3-nav",
            family: .ttsPlan,
            tier: "S",
            input: "epub-v3-nav",
            config: .standard
        ) { fx in
            let book = try fx.book(id: "epub-v3-nav")
            let epub = try fx.epubBook(for: book)
            return { blackHole(TTSTextPlanner.planEPUB(epub).count) }
        })

        list.append(BenchmarkCase(
            id: "sync.outbox.500",
            family: .syncOutbox,
            tier: "S",
            input: "500 outbox records",
            config: .standard
        ) { fx in
            let items = CorpusBenchFixtures.makeOutboxItems(count: 500)
            let changeIDs = items.map(\.changeId)
            let dbDir = fx.scratchRoot.appendingPathComponent("sync-outbox-500", isDirectory: true)
            return {
                if FileManager.default.fileExists(atPath: dbDir.path) {
                    try FileManager.default.removeItem(at: dbDir)
                }
                let store = try SyncStore(directory: dbDir)
                try store.inTransaction {
                    for item in items { store.enqueue(item) }
                }
                let queued = store.outbox()
                store.removeOutbox(changeIds: changeIDs)
                blackHole(queued.count &+ store.outboxCount())
            }
        })

        return list
    }

    private static func makeSyntheticPackage(for book: CorpusBook, count: Int) -> SidecarPackage {
        let identity = FrontMatter(kind: "notes", document: book.fileName, fingerprint: "sha256:synthetic")
        var pkg = SidecarPackage.empty(identity: identity)
        let quotes = book.expect.quotes ?? []
        guard !quotes.isEmpty else { return pkg }
        for i in 0..<count {
            let q = quotes[i % quotes.count]
            pkg.highlights.highlights.append(HighlightEntry(
                id: String(format: "h_%04d", i + 1),
                color: (i % 6) + 1,
                page: q.page,
                quote: q.quote,
                prefix: q.prefix,
                suffix: q.suffix
            ))
        }
        return pkg
    }
}
