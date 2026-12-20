import AppKit
import Foundation
import PDFKit
import ReaderCore
import ReaderSync
import ReaderTestSupport
import WebKit
import XCTest
@testable import Reader

class CorpusIntegrationTestBase: XCTestCase {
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

    /// Runs openable Tier S manifest books with `mac` in `platforms` for one storage mode,
    /// optionally partitioned into `shardCount` deterministic interleaved shards for XCTest parallelism.
    func runTierSCorpus(mode: AppStorageMode, shard: Int = 0, of shardCount: Int = 1) throws {
        precondition(shardCount >= 1 && shard >= 0 && shard < shardCount)
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let allBooks = manifest.books(tier: .small, platform: .mac, opens: true)
        XCTAssertFalse(allBooks.isEmpty, "Manifest must contain openable Tier S mac books")
        let books = shardCount == 1
            ? allBooks
            : allBooks.enumerated().filter { $0.offset % shardCount == shard }.map(\.element)
        XCTAssertFalse(books.isEmpty, "Shard \(shard)/\(shardCount) must contain at least one book")

        for book in books {
            try autoreleasepool {
                try runCorpusBookCase(book: book, mode: mode, paths: paths)
            }
        }
    }

    func runNewEditionReanchoringSuite() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let booksWithNewEdition = manifest.books(tier: .small, platform: .mac, opens: true)
            .filter { $0.variants?.newEdition != nil }
        XCTAssertGreaterThanOrEqual(booksWithNewEdition.count, 3, "Expected PDF, EPUB, and Markdown new-edition books")

        for oldBook in booksWithNewEdition {
            guard let nextBook = manifest.newEdition(for: oldBook),
                  let expectedReanchor = nextBook.expect.reanchor else {
                XCTFail("Missing new-edition manifest entry or expect.reanchor for \(oldBook.id)")
                continue
            }
            try autoreleasepool {
                try runNewEditionCase(oldBook: oldBook, newBook: nextBook, expected: expectedReanchor, paths: paths)
            }
        }
    }

    func runBrokenBooksSuite() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let brokenBooks = manifest.books(tier: .small, platform: .mac, opens: false)
        XCTAssertGreaterThanOrEqual(brokenBooks.count, 4, "Expected broken PDF, EPUB, and Markdown books")

        for book in brokenBooks {
            try autoreleasepool {
                try runBrokenBookCase(book: book, paths: paths)
            }
        }
    }

    // MARK: - Full Book x Storage Mode Flow

    private func runCorpusBookCase(book: CorpusBook, mode: AppStorageMode, paths: CorpusPaths) throws {
        AppTestHarness.resetIsolatedAppState()
        let caseName = "\(book.id)-\(mode.rawValue)"
        var spans: [String: Double] = [:]
        var started = ProcessInfo.processInfo.systemUptime
        func record(_ operation: String) {
            let now = ProcessInfo.processInfo.systemUptime
            spans[operation] = now - started
            started = now
        }
        defer {
            record("cleanup")
            let output = AppTestHarness.artifactBaseDir().appendingPathComponent("timing-\(caseName).json")
            do {
                try JSONEncoder().encode(spans).write(to: output, options: .atomic)
            } catch {
                XCTFail("Cannot record corpus timings for \(caseName): \(error)")
            }
        }
        let staged = try AppTestHarness.stageBook(book, mode: mode, paths: paths, caseName: caseName)
        var keepScratchOnFailure = false
        defer {
            AppTestHarness.closeAllOpenDocuments()
            if !keepScratchOnFailure { staged.cleanup() }
        }

        // Configure deterministic in-memory AI fake for word lookup (no network, no keychain).
        let env = AppEnvironment.current
        _ = try? env.secrets.update(account: "openai", secret: "test-openai-key")
        var settings = env.settings.load()
        settings.defaultProvider = .openai
        settings.lookupUsesDefault = true
        settings.fastLookupEnabled = false
        env.settings.save(settings)

        func fail(step: String, expected: String, actual: String, session: ReaderSession? = nil, window: NSWindow? = nil) {
            keepScratchOnFailure = true
            let sidecarURL = session.map { URL(fileURLWithPath: $0.writesToVault ? ($0.bookFolder ?? $0.directory) : $0.directory) }
            AppTestHarness.failWithEvidence(
                caseName: caseName,
                bookID: book.id,
                storageMode: mode.rawValue,
                step: step,
                expected: expected,
                actual: actual,
                scratchDir: staged.caseDir,
                sidecarDir: sidecarURL,
                window: window
            )
        }

        record("stage")
        // 1. Open and wait on reader.page.firstDrawn (20s timeout for Tier S, zero fixed sleeps).
        let seqBeforeOpen = env.signals.latestSeq
        let (doc, wc): (ReaderDocument, ReaderWindowController)
        do {
            (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        } catch {
            fail(step: "openDocument", expected: "document opens cleanly", actual: "\(error)")
            return
        }
        guard let session = doc.session else {
            fail(step: "openDocument", expected: "non-nil ReaderSession", actual: "nil", window: wc.window)
            return
        }

        // Handle password-protected PDF before waiting on text extraction.
        var textSeq = seqBeforeOpen
        if let password = book.expect.password {
            textSeq = env.signals.latestSeq
            let unlocked = wc.pdfController?.unlockPDF(password: password) ?? session.unlockPDF(password: password)
            if !unlocked {
                fail(step: "unlockPDF", expected: "unlock succeeds with manifest password", actual: "false", session: session, window: wc.window)
                return
            }
        }

        if AppTestHarness.waitForSignal(
            ReaderSignals.pageFirstDrawn,
            since: seqBeforeOpen,
            documentPath: staged.bookFileURL.path,
            timeout: 20
        ) == nil {
            fail(step: "waitForFirstDrawn", expected: "reader.page.firstDrawn within 20s", actual: "timed out", session: session, window: wc.window)
            return
        }

        if session.bookText == nil {
            _ = AppTestHarness.waitForSignal(
                ReaderSignals.bookTextReady,
                since: textSeq,
                documentPath: staged.bookFileURL.path,
                timeout: 20
            )
        }
        guard let bookText = session.bookText else {
            fail(step: "bookTextReady", expected: "non-nil bookText", actual: "nil", session: session, window: wc.window)
            return
        }

        record("open")
        // 2. Verify storage mode took effect.
        switch mode {
        case .sidecar:
            if session.usesVault || session.placement != .sibling {
                fail(step: "storageMode", expected: "sibling sidecar", actual: "usesVault=\(session.usesVault) placement=\(session.placement)", session: session, window: wc.window)
                return
            }
        case .fallback:
            if book.format != .readerNotes && (session.usesVault || session.placement != .applicationSupport) {
                fail(step: "storageMode", expected: "applicationSupport fallback", actual: "usesVault=\(session.usesVault) placement=\(session.placement)", session: session, window: wc.window)
                return
            }
        case .vault:
            if !session.usesVault || !session.writesToVault {
                fail(step: "storageMode", expected: "usesVault=true writesToVault=true", actual: "usesVault=\(session.usesVault) writesToVault=\(session.writesToVault)", session: session, window: wc.window)
                return
            }
        }

        // 3. Verify manifest expectations (pages, TOC, text, pre-existing .reader entries).
        if let expectedPages = book.expect.pages, session.pageCount != expectedPages {
            fail(step: "expect.pages", expected: "\(expectedPages)", actual: "\(session.pageCount)", session: session, window: wc.window)
            return
        }
        if let expectedTOC = book.expect.toc, !expectedTOC.isEmpty {
            let actualTitles = session.outline.map(\.title)
            let expectedTitles = expectedTOC.map(\.title)
            if actualTitles != expectedTitles {
                fail(step: "expect.toc", expected: "\(expectedTitles)", actual: "\(actualTitles)", session: session, window: wc.window)
                return
            }
        }
        if let expectedTexts = book.expect.text {
            for check in expectedTexts {
                let idx = check.page - 1
                guard bookText.pages.indices.contains(idx) else {
                    fail(step: "expect.text", expected: "page \(check.page) exists", actual: "only \(bookText.pages.count) pages", session: session, window: wc.window)
                    return
                }
                let pageText = bookText.pages[idx].text
                if !pageText.contains(check.contains) {
                    fail(step: "expect.text", expected: "page \(check.page) contains '\(check.contains)'", actual: "text='\(pageText.prefix(200))'", session: session, window: wc.window)
                    return
                }
            }
        }
        if mode == .sidecar, let expectedEntries = book.expect.entries {
            let actualColors = Set(session.highlights.map(\.color)).sorted()
            let actualLookups = session.words.reduce(0) { $0 + $1.lookups.count }
            if session.notes.count != expectedEntries.notes ||
                session.highlights.count != expectedEntries.highlights ||
                session.words.count != expectedEntries.words ||
                actualLookups != expectedEntries.lookups ||
                session.marks.count != expectedEntries.marks ||
                session.bookmarks.count != expectedEntries.bookmarks ||
                actualColors != expectedEntries.colors.sorted() {
                fail(
                    step: "expect.entries",
                    expected: "\(expectedEntries)",
                    actual: "notes=\(session.notes.count) hl=\(session.highlights.count) words=\(session.words.count) lookups=\(actualLookups) marks=\(session.marks.count) bookmarks=\(session.bookmarks.count) colors=\(actualColors)",
                    session: session,
                    window: wc.window
                )
                return
            }
        }

        // 4. For text-bearing books with quotes, test highlights 1-6, note, word lookup, bookmark, mark,
        //    web JS painting & find, saveNow + ReaderCore disk verification, and close/reopen restore.
        if let quotes = book.expect.quotes, !quotes.isEmpty {
            let selections = buildSixColorSelections(for: book, quotes: quotes, session: session, bookText: bookText)
            let existingHighlightCount = session.highlights.count
            var createdHighlightQuotes: [(color: Int, quote: String, page: Int?, cfi: String?)] = []

            for (idx, sel) in selections.enumerated() {
                let color = (idx % 6) + 1
                session.selection = sel
                session.highlight(color: color)
                createdHighlightQuotes.append((color: color, quote: sel.text, page: sel.page, cfi: sel.cfi))
            }

            let expectedColors = Set(1...6)
            let actualHighlightColors = Set(session.highlights.map(\.color))
            if !expectedColors.isSubset(of: actualHighlightColors) {
                fail(step: "highlights.colors", expected: "colors 1..6", actual: "\(actualHighlightColors.sorted())", session: session, window: wc.window)
                return
            }

            // Add a note on the primary quote.
            let noteBody = "AppTest note for \(book.id) in \(mode.rawValue)"
            let primarySelection = selections[0]
            session.selection = primarySelection
            session.addNote(body: noteBody)
            // Dismiss note popover so edits flush cleanly.
            wc.notePopover.closeIfShown()

            record("annotations")
            // Look up one word from the primary quote.
            env.fakeHTTPTransport?.enqueueOpenAI(text: "noun\nA curated test definition.\nIn context: used for integration testing.")
            session.selection = primarySelection
            let priorLookups = session.words.reduce(0) { $0 + $1.lookups.count }
            session.lookUp()
            // Occurrences are recorded synchronously. A transient popover can
            // dismiss and cancel the request before its fake reply arrives.
            XCTAssertEqual(session.words.reduce(0) { $0 + $1.lookups.count }, priorLookups + 1)
            XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) {
                if case .loading = session.lookup?.status { return false }
                return true
            }, "Lookup still loading in \(caseName)")
            record("lookup")
            let expectedWord = primarySelection.text
                .split(whereSeparator: { !$0.isLetter && $0 != "'" && $0 != "’" && $0 != "-" })
                .first.map(String.init) ?? primarySelection.text

            // Add a bookmark (toggle on if not present).
            if !session.bookmarkExistsForCurrentPosition() {
                session.addBookmark()
            }
            let expectedBookmarkCount = session.bookmarks.count

            // Add a local mark 'a' via ReaderSession.handleMarkEvent.
            addLocalMark(letter: "a", session: session, window: wc.window)
            let expectedMarkCount = session.marks.count

            // For EPUB and Markdown: exercise window.readerPaint and window.readerFind in the real WKWebView.
            if session.isWebDocument {
                guard let webVC = wc.webController, let webView = webVC.webView else {
                    fail(step: "webView", expected: "non-nil WKWebView", actual: "nil", session: session, window: wc.window)
                    return
                }
                let loaded = AppTestHarness.waitUntil(timeout: 10) { webVC.spineLoaded }
                if !loaded {
                    fail(step: "webView.spineLoaded", expected: "true", actual: "false", session: session, window: wc.window)
                    return
                }

                // Trigger window.readerPaint explicitly with session highlights and verify DOM element count.
                let paintPayload = makeWebPaintJSON(highlights: session.highlights)
                do {
                    _ = try AppTestHarness.evaluateJS("window.readerPaint(\(paintPayload));", in: webView)
                    let paintedCountRaw = try AppTestHarness.evaluateJS(
                        "new Set([...document.querySelectorAll(\"span[class^='reader-hl-']\")].map(el => el.dataset.annotationId)).size",
                        in: webView
                    )
                    let paintedCount = (paintedCountRaw as? NSNumber)?.intValue ?? -1
                    if paintedCount != session.highlights.count {
                        fail(
                            step: "webView.readerPaint",
                            expected: "\(session.highlights.count) painted highlight IDs in DOM",
                            actual: "\(paintedCount) (created=\(createdHighlightQuotes.count), preExisting=\(existingHighlightCount))",
                            session: session,
                            window: wc.window
                        )
                        return
                    }

                    // Run window.readerFind for the first manifest quote and verify match + selection.
                    let escapedQuote = escapeJS(quotes[0].quote)
                    let foundRaw = try AppTestHarness.evaluateJS("window.readerFind('\(escapedQuote)', true, true)", in: webView)
                    let found = (foundRaw as? Bool) ?? ((foundRaw as? NSNumber)?.boolValue ?? false)
                    let selectedRaw = try AppTestHarness.evaluateJS("String(window.getSelection())", in: webView) as? String ?? ""
                    if !found || selectedRaw.lowercased() != quotes[0].quote.lowercased() {
                        fail(
                            step: "webView.readerFind",
                            expected: "found=true selection='\(quotes[0].quote)'",
                            actual: "found=\(found) selection='\(selectedRaw)'",
                            session: session,
                            window: wc.window
                        )
                        return
                    }
                } catch {
                    fail(step: "webView.js", expected: "JS evaluation succeeds", actual: "\(error)", session: session, window: wc.window)
                    return
                }
            }

            record("bookmark, mark and web")
            // 5. Save via saveNow() and wait for reader.sidecar.saved.
            let expectedHighlights = session.highlights
            let expectedNotes = session.notes
            let expectedWords = session.words
            let expectedMarks = session.marks
            let expectedBookmarks = session.bookmarks
            let savedDirectory = session.directory
            let savedBookFolder = session.bookFolder
            let savedVaultNotesFolder = session.vaultNotesFolder
            let savedFingerprint = session.fingerprint

            let seqBeforeSave = env.signals.latestSeq
            do {
                try session.saveNow()
            } catch {
                fail(step: "saveNow", expected: "saveNow succeeds", actual: "\(error)", session: session, window: wc.window)
                return
            }
            if AppTestHarness.waitForSignal(
                ReaderSignals.sidecarSaved,
                since: seqBeforeSave,
                documentPath: staged.bookFileURL.path,
                timeout: 10
            ) == nil {
                fail(step: "waitForSidecarSaved", expected: "reader.sidecar.saved signal", actual: "timed out", session: session, window: wc.window)
                return
            }

            record("save")
            // 6. Parse written sidecar or vault files directly from disk with ReaderCore and verify every entry.
            if mode == .vault {
                guard let bookFolder = savedBookFolder else {
                    fail(step: "vault.diskVerify", expected: "non-nil bookFolder", actual: "nil", session: session, window: wc.window)
                    return
                }
                let notesDir = Paths.join(bookFolder, savedVaultNotesFolder)
                let mdFiles = ((try? env.fs.list(notesDir)) ?? []).filter { $0.hasSuffix(".md") }
                var diskBlocks: [VaultNoteBlock] = []
                for name in mdFiles.sorted() {
                    if let text = try? env.fs.readString(Paths.join(notesDir, name)) {
                        diskBlocks.append(contentsOf: VaultNoteFile.blocks(text))
                    }
                }
                let diskHighlightIDs = Set(diskBlocks.filter { $0.color != nil }.map(\.id))
                let expectedHighlightIDs = Set(expectedHighlights.map(\.id))
                if diskHighlightIDs != expectedHighlightIDs {
                    fail(step: "vault.highlightsOnDisk", expected: "\(expectedHighlightIDs.sorted())", actual: "\(diskHighlightIDs.sorted())", session: session, window: wc.window)
                    return
                }
                if !diskBlocks.contains(where: { $0.body.contains(noteBody) }) {
                    fail(step: "vault.noteOnDisk", expected: "block containing '\(noteBody)'", actual: "\(diskBlocks.map(\.body))", session: session, window: wc.window)
                    return
                }
                let vaultSettings = VaultBookSettings.load(bookFolder: bookFolder, fs: env.fs)
                if vaultSettings.view.bookmarks.count != expectedBookmarkCount {
                    fail(step: "vault.bookmarksOnDisk", expected: "\(expectedBookmarkCount)", actual: "\(vaultSettings.view.bookmarks.count)", session: session, window: wc.window)
                    return
                }
                let vocabPath = VaultPaths.vocabularyFile(bookFolder: bookFolder, settings: vaultSettings, fs: env.fs)
                let vocabText = (try? env.fs.readString(vocabPath)) ?? ""
                let vocabEntries = VocabularyFile.parse(vocabText)
                if !vocabEntries.contains(where: { WordStore.normalize($0.word) == WordStore.normalize(expectedWord) }) {
                    fail(step: "vault.wordsOnDisk", expected: "word '\(expectedWord)' in vocabulary file", actual: "\(vocabEntries.map(\.word))", session: session, window: wc.window)
                    return
                }
                let diskMarks = BookMarks.load(applicationSupport: env.paths.support, fingerprint: savedFingerprint, fs: env.fs)
                if diskMarks.count != expectedMarkCount {
                    fail(step: "vault.marksOnDisk", expected: "\(expectedMarkCount)", actual: "\(diskMarks.count)", session: session, window: wc.window)
                    return
                }
            } else {
                do {
                    let diskPackage = try SidecarPackage.read(from: savedDirectory, fs: env.fs)
                    if diskPackage.highlights.highlights.count != expectedHighlights.count {
                        fail(step: "sidecar.highlightsOnDisk", expected: "\(expectedHighlights.count)", actual: "\(diskPackage.highlights.highlights.count)", session: session, window: wc.window)
                        return
                    }
                    let diskColors = Set(diskPackage.highlights.highlights.map(\.color))
                    if !expectedColors.isSubset(of: diskColors) {
                        fail(step: "sidecar.highlightColorsOnDisk", expected: "1..6", actual: "\(diskColors.sorted())", session: session, window: wc.window)
                        return
                    }
                    if !diskPackage.notes.notes.contains(where: { $0.body == noteBody }) {
                        fail(step: "sidecar.noteOnDisk", expected: "note with body '\(noteBody)'", actual: "\(diskPackage.notes.notes.map(\.body))", session: session, window: wc.window)
                        return
                    }
                    if diskPackage.words.words.count != expectedWords.count ||
                        !diskPackage.words.words.contains(where: { WordStore.normalize($0.word) == WordStore.normalize(expectedWord) }) {
                        fail(step: "sidecar.wordsOnDisk", expected: "\(expectedWords.map(\.word))", actual: "\(diskPackage.words.words.map(\.word))", session: session, window: wc.window)
                        return
                    }
                    if diskPackage.state.bookmarks.count != expectedBookmarks.count {
                        fail(step: "sidecar.bookmarksOnDisk", expected: "\(expectedBookmarks.count)", actual: "\(diskPackage.state.bookmarks.count)", session: session, window: wc.window)
                        return
                    }
                    if diskPackage.marks.marks.count != expectedMarks.count {
                        fail(step: "sidecar.marksOnDisk", expected: "\(expectedMarks.count)", actual: "\(diskPackage.marks.marks.count)", session: session, window: wc.window)
                        return
                    }
                } catch {
                    fail(step: "sidecar.read", expected: "SidecarPackage.read succeeds", actual: "\(error)", session: session, window: wc.window)
                    return
                }
            }

            record("parse")
            // 7. Close window, reopen book, and verify every entry is restored at the same anchor.
            AppTestHarness.closeDocument(doc, windowController: wc)

            let seqBeforeReopen = env.signals.latestSeq
            let (doc2, wc2): (ReaderDocument, ReaderWindowController)
            do {
                (doc2, wc2) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
            } catch {
                fail(step: "reopenDocument", expected: "reopen succeeds", actual: "\(error)")
                return
            }
            guard let session2 = doc2.session else {
                fail(step: "reopenDocument", expected: "non-nil session on reopen", actual: "nil", window: wc2.window)
                return
            }
            if let password = book.expect.password {
                _ = wc2.pdfController?.unlockPDF(password: password)
            }
            if AppTestHarness.waitForSignal(
                ReaderSignals.pageFirstDrawn,
                since: seqBeforeReopen,
                documentPath: staged.bookFileURL.path,
                timeout: 20
            ) == nil {
                fail(step: "reopen.firstDrawn", expected: "reader.page.firstDrawn on reopen", actual: "timed out", session: session2, window: wc2.window)
                return
            }

            // Compare restored highlights (id, color, quote, anchor page/cfi).
            let restoredByID = Dictionary(uniqueKeysWithValues: session2.highlights.map { ($0.id, $0) })
            if restoredByID.count != expectedHighlights.count {
                fail(step: "reopen.highlights", expected: "\(expectedHighlights.count)", actual: "\(restoredByID.count)", session: session2, window: wc2.window)
                return
            }
            for orig in expectedHighlights {
                guard let restored = restoredByID[orig.id] else {
                    fail(step: "reopen.highlightMissing", expected: "highlight \(orig.id)", actual: "missing", session: session2, window: wc2.window)
                    return
                }
                if restored.color != orig.color || restored.quote != orig.quote {
                    fail(step: "reopen.highlightFields", expected: "color=\(orig.color) quote=\(orig.quote)", actual: "color=\(restored.color) quote=\(restored.quote)", session: session2, window: wc2.window)
                    return
                }
                if session2.isPDF, restored.page != orig.page {
                    fail(step: "reopen.highlightAnchorPDF", expected: "page=\(String(describing: orig.page))", actual: "page=\(String(describing: restored.page))", session: session2, window: wc2.window)
                    return
                }
                if !session2.isPDF, mode != .vault, restored.cfi != orig.cfi {
                    fail(step: "reopen.highlightAnchorWeb", expected: "cfi=\(String(describing: orig.cfi))", actual: "cfi=\(String(describing: restored.cfi))", session: session2, window: wc2.window)
                    return
                }
            }
            if !session2.notes.contains(where: { $0.body == noteBody }) {
                fail(step: "reopen.note", expected: "note '\(noteBody)'", actual: "\(session2.notes.map(\.body))", session: session2, window: wc2.window)
                return
            }
            if !session2.words.contains(where: { WordStore.normalize($0.word) == WordStore.normalize(expectedWord) }) {
                fail(step: "reopen.word", expected: "word '\(expectedWord)'", actual: "\(session2.words.map(\.word))", session: session2, window: wc2.window)
                return
            }
            if session2.bookmarks.count != expectedBookmarks.count {
                fail(step: "reopen.bookmarks", expected: "\(expectedBookmarks.count)", actual: "\(session2.bookmarks.count)", session: session2, window: wc2.window)
                return
            }
            if session2.marks.count != expectedMarks.count {
                fail(step: "reopen.marks", expected: "\(expectedMarks.count)", actual: "\(session2.marks.count)", session: session2, window: wc2.window)
                return
            }

            AppTestHarness.closeDocument(doc2, windowController: wc2)
        } else {
            AppTestHarness.closeDocument(doc, windowController: wc)
        }

        record("reopen")
        // 8. Verify book bytes were NEVER modified (spec §4).
        do {
            try staged.hashGuard.verify()
        } catch {
            fail(step: "bookHashGuard", expected: "book bytes unchanged", actual: "\(error)")
        }
    }

    // MARK: - New Edition Re-anchoring

    private func runNewEditionCase(
        oldBook: CorpusBook,
        newBook: CorpusBook,
        expected: CorpusReanchor,
        paths: CorpusPaths
    ) throws {
        AppTestHarness.resetIsolatedAppState()
        let caseName = "reanchor-\(oldBook.id)-to-\(newBook.id)"
        let staged = try AppTestHarness.stageBook(oldBook, mode: .sidecar, paths: paths, caseName: caseName)
        var keepScratchOnFailure = false
        defer {
            AppTestHarness.closeAllOpenDocuments()
            if !keepScratchOnFailure { staged.cleanup() }
        }

        func fail(step: String, expectedMsg: String, actualMsg: String, window: NSWindow? = nil) {
            keepScratchOnFailure = true
            AppTestHarness.failWithEvidence(
                caseName: caseName,
                bookID: oldBook.id,
                storageMode: "sidecar-reanchor",
                step: step,
                expected: expectedMsg,
                actual: actualMsg,
                scratchDir: staged.caseDir,
                window: window
            )
        }

        let env = AppEnvironment.current
        let seq1 = env.signals.latestSeq
        let (doc1, wc1) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        guard let session1 = doc1.session else {
            fail(step: "openOld", expectedMsg: "non-nil session", actualMsg: "nil", window: wc1.window)
            return
        }
        guard AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq1, documentPath: staged.bookFileURL.path, timeout: 20) != nil else {
            fail(step: "openOld.firstDrawn", expectedMsg: "firstDrawn", actualMsg: "timed out", window: wc1.window)
            return
        }
        if session1.bookText == nil {
            _ = AppTestHarness.waitForSignal(ReaderSignals.bookTextReady, since: seq1, documentPath: staged.bookFileURL.path, timeout: 20)
        }

        // Create one highlight for each reanchor expectation on the old edition.
        var quoteToID: [String: String] = [:]
        for (idx, item) in expected.results.enumerated() {
            let sel = selectionContext(
                quote: item.quote,
                prefix: item.prefix,
                suffix: item.suffix,
                page: item.page,
                session: session1
            )
            session1.selection = sel
            session1.highlight(color: (idx % 6) + 1)
            if let created = session1.highlights.last {
                quoteToID[item.quote] = created.id
            }
        }
        try session1.saveNow()
        try staged.hashGuard.verify()
        AppTestHarness.closeDocument(doc1, windowController: wc1)

        // Swap in the new-edition bytes into the scratch copy under the same filename.
        let newEditionSource = paths.url(for: newBook)
        let newBytes = try Data(contentsOf: newEditionSource)
        try newBytes.write(to: staged.bookFileURL, options: .atomic)
        let newGuard = try BookHashGuard.snapshot(books: [staged.bookFileURL], root: staged.bookDir)

        let seq2 = env.signals.latestSeq
        let (doc2, wc2) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        guard let session2 = doc2.session else {
            fail(step: "openNew", expectedMsg: "non-nil session", actualMsg: "nil", window: wc2.window)
            return
        }
        guard AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq2, documentPath: staged.bookFileURL.path, timeout: 20) != nil else {
            fail(step: "openNew.firstDrawn", expectedMsg: "firstDrawn", actualMsg: "timed out", window: wc2.window)
            return
        }
        if session2.bookText == nil {
            _ = AppTestHarness.waitForSignal(ReaderSignals.bookTextReady, since: seq2, documentPath: staged.bookFileURL.path, timeout: 20)
        }
        guard let bookText2 = session2.bookText else {
            fail(step: "openNew.bookText", expectedMsg: "non-nil bookText", actualMsg: "nil", window: wc2.window)
            return
        }

        if !session2.needsReanchor {
            fail(step: "needsReanchor", expectedMsg: "true after new-edition swap", actualMsg: "false", window: wc2.window)
            return
        }

        let corpus = session2.markdown?.textCorpus() ?? bookText2.corpus()
        for item in expected.results {
            let hit = Reanchorer.locate(quote: item.quote, prefix: item.prefix, suffix: item.suffix, in: corpus)
            switch item.outcome {
            case .exactContext:
                guard let hit, hit.confidence == .exactContext else {
                    fail(step: "reanchor.locate", expectedMsg: "exactContext for '\(item.quote)'", actualMsg: "\(String(describing: hit))", window: wc2.window)
                    return
                }
                let actualPage = hit.page
                    ?? hit.spineIndex.map { $0 + 1 }
                    ?? hit.cfi.flatMap { MarkdownAnchor(value: $0)?.sectionIndex }.map { $0 + 1 }
                if let expectedPage = item.newPage, actualPage != expectedPage {
                    fail(step: "reanchor.newPage", expectedMsg: "page \(expectedPage) for '\(item.quote)'", actualMsg: "\(String(describing: actualPage))", window: wc2.window)
                    return
                }
            case .quoteOnly:
                guard let hit, hit.confidence == .quoteOnly else {
                    fail(step: "reanchor.locate", expectedMsg: "quoteOnly for '\(item.quote)'", actualMsg: "\(String(describing: hit))", window: wc2.window)
                    return
                }
                let actualPage = hit.page
                    ?? hit.spineIndex.map { $0 + 1 }
                    ?? hit.cfi.flatMap { MarkdownAnchor(value: $0)?.sectionIndex }.map { $0 + 1 }
                if let expectedPage = item.newPage, actualPage != expectedPage {
                    fail(step: "reanchor.newPage", expectedMsg: "page \(expectedPage) for '\(item.quote)'", actualMsg: "\(String(describing: actualPage))", window: wc2.window)
                    return
                }
            case .unresolved:
                if hit != nil {
                    fail(step: "reanchor.locate", expectedMsg: "unresolved (nil) for '\(item.quote)'", actualMsg: "\(String(describing: hit))", window: wc2.window)
                    return
                }
            }
        }

        // Also exercise session.reanchor() end-to-end and confirm unresolved IDs and notice match.
        let expectedUnresolvedIDs = Set(expected.results.filter { $0.outcome == .unresolved }.compactMap { quoteToID[$0.quote] })
        var pkgCopy = session2.package
        let report = Reanchorer.apply(package: &pkgCopy, corpus: corpus)
        if Set(report.unresolvedIDs) != expectedUnresolvedIDs {
            fail(step: "reanchor.apply", expectedMsg: "unresolved=\(expectedUnresolvedIDs)", actualMsg: "\(report.unresolvedIDs)", window: wc2.window)
            return
        }
        session2.reanchor()
        XCTAssertFalse(session2.needsReanchor, "session.reanchor() should clear needsReanchor")

        try newGuard.verify()
        AppTestHarness.closeDocument(doc2, windowController: wc2)
    }

    // MARK: - Broken Books

    private func runBrokenBookCase(book: CorpusBook, paths: CorpusPaths) throws {
        AppTestHarness.resetIsolatedAppState()
        let caseName = "broken-\(book.id)"
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: caseName)
        var keepScratchOnFailure = false
        defer {
            AppTestHarness.closeAllOpenDocuments()
            if !keepScratchOnFailure { staged.cleanup() }
        }

        let env = AppEnvironment.current
        let result = AppTestHarness.attemptOpenDocument(at: staged.openURL, timeout: 15)
        if result.timedOut {
            keepScratchOnFailure = true
            AppTestHarness.failWithEvidence(
                caseName: caseName, bookID: book.id, storageMode: "sidecar",
                step: "broken.open", expected: "fails quickly with error", actual: "timed out",
                scratchDir: staged.caseDir
            )
            return
        }
        if result.document != nil || result.error == nil {
            keepScratchOnFailure = true
            AppTestHarness.failWithEvidence(
                caseName: caseName, bookID: book.id, storageMode: "sidecar",
                step: "broken.open", expected: "open returns error for \(book.expect.error ?? "broken")",
                actual: "document=\(String(describing: result.document)) error=\(String(describing: result.error))",
                scratchDir: staged.caseDir
            )
            return
        }

        // Confirm error message matches expected kind.
        let errText = "\(result.error!) \(result.error!.localizedDescription)".lowercased()
        if let expectedKind = book.expect.error {
            let matchesKind: Bool
            switch expectedKind {
            case "invalid-pdf": matchesKind = errText.contains("pdf")
            case "invalid-zip": matchesKind = errText.contains("zip") || errText.contains("signature") || errText.contains("truncated")
            case "missing-opf": matchesKind = errText.contains("opf") || errText.contains("container") || errText.contains("package") || errText.contains("epub")
            case "invalid-utf8": matchesKind = errText.contains("utf-8") || errText.contains("markdown")
            default: matchesKind = !errText.isEmpty
            }
            if !matchesKind {
                keepScratchOnFailure = true
                AppTestHarness.failWithEvidence(
                    caseName: caseName, bookID: book.id, storageMode: "sidecar",
                    step: "broken.errorKind", expected: expectedKind, actual: errText,
                    scratchDir: staged.caseDir
                )
                return
            }
        }

        // Confirm ZERO sidecar written (neither sibling `.reader` nor fallback under Application Support).
        let siblings = (try? FileManager.default.contentsOfDirectory(atPath: staged.bookDir.path)) ?? []
        let createdSiblingSidecars = siblings.filter { $0.hasSuffix(".reader") }
        let fallbackRoot = Paths.join(env.paths.support, "Sidecars")
        let fallbackSidecars = (try? FileManager.default.contentsOfDirectory(atPath: fallbackRoot)) ?? []
        if !createdSiblingSidecars.isEmpty || !fallbackSidecars.isEmpty {
            keepScratchOnFailure = true
            AppTestHarness.failWithEvidence(
                caseName: caseName, bookID: book.id, storageMode: "sidecar",
                step: "broken.noSidecar",
                expected: "no sidecar created",
                actual: "sibling=\(createdSiblingSidecars) fallback=\(fallbackSidecars)",
                scratchDir: staged.caseDir
            )
            return
        }

        try staged.hashGuard.verify()
    }

    // MARK: - Helpers

    private func buildSixColorSelections(
        for book: CorpusBook,
        quotes: [CorpusQuote],
        session: ReaderSession,
        bookText: BookText
    ) -> [SelectionContext] {
        var result: [SelectionContext] = []
        var usedQuotes = Set<String>()

        for quote in quotes {
            let key = quote.quote.lowercased()
            if usedQuotes.insert(key).inserted {
                result.append(selectionContext(
                    quote: quote.quote,
                    prefix: quote.prefix,
                    suffix: quote.suffix,
                    page: quote.page,
                    session: session
                ))
            }
        }

        // Top up to 6 distinct non-overlapping quotes from bookText so all 6 colors (1-6)
        // exist simultaneously as distinct highlights and all paint in WKWebView without colliding.
        if result.count < 6 {
            let fullTextLower = bookText.pages.map(\.text).joined(separator: "\n").lowercased()
            for (pageIdx, page) in bookText.pages.enumerated() where result.count < 6 {
                let pageNumber = page.page ?? (pageIdx + 1)
                let tokens = extractUniqueTokens(from: page.text)
                for token in tokens where result.count < 6 {
                    let lower = token.lowercased()
                    guard !usedQuotes.contains(lower) else { continue }
                    // Avoid substring overlap with any already chosen quote so DOM painting never collides.
                    let overlaps = usedQuotes.contains { existing in
                        existing.contains(lower) || lower.contains(existing)
                    }
                    guard !overlaps else { continue }
                    // Ensure token appears once in the whole book so readerPaint / anchors are unambiguous.
                    guard countOccurrences(of: lower, in: fullTextLower) == 1 else { continue }
                    guard let range = page.text.range(of: token) else { continue }
                    let prefix = String(page.text[page.text.startIndex..<range.lowerBound].suffix(24))
                    let suffix = String(page.text[range.upperBound..<page.text.endIndex].prefix(24))
                    usedQuotes.insert(lower)
                    result.append(selectionContext(
                        quote: token,
                        prefix: prefix,
                        suffix: suffix,
                        page: pageNumber,
                        session: session
                    ))
                }
            }
        }
        // Fallback for non-space-delimited scripts (e.g. vertical Japanese): extract non-overlapping 2-char spans.
        if result.count < 6 {
            let fullTextLower = bookText.pages.map(\.text).joined(separator: "\n").lowercased()
            for (pageIdx, page) in bookText.pages.enumerated() where result.count < 6 {
                let pageNumber = page.page ?? (pageIdx + 1)
                let chars = Array(page.text)
                var i = 0
                while i + 2 <= chars.count && result.count < 6 {
                    let span = String(chars[i..<(i + 2)])
                    if span.contains(where: { $0.isWhitespace || $0.isPunctuation || $0.isSymbol || $0.isNewline }) {
                        i += 1
                        continue
                    }
                    let lower = span.lowercased()
                    if usedQuotes.contains(lower) {
                        i += 1
                        continue
                    }
                    let overlaps = usedQuotes.contains { existing in
                        existing.contains(lower) || lower.contains(existing)
                    }
                    if overlaps || countOccurrences(of: lower, in: fullTextLower) != 1 {
                        i += 1
                        continue
                    }
                    guard let range = page.text.range(of: span) else {
                        i += 1
                        continue
                    }
                    let prefix = String(page.text[page.text.startIndex..<range.lowerBound].suffix(24))
                    let suffix = String(page.text[range.upperBound..<page.text.endIndex].prefix(24))
                    usedQuotes.insert(lower)
                    result.append(selectionContext(
                        quote: span,
                        prefix: prefix,
                        suffix: suffix,
                        page: pageNumber,
                        session: session
                    ))
                    i += 2
                }
            }
        }
        return result
    }

    private func selectionContext(
        quote: String,
        prefix: String,
        suffix: String,
        page: Int,
        session: ReaderSession
    ) -> SelectionContext {
        let sectionIndex = max(page - 1, 0)
        let cfi: String?
        let sectionTitle: String?
        let pdfPage: Int?
        switch session.bookKind {
        case .pdf:
            pdfPage = page
            cfi = nil
            sectionTitle = session.bookText?.pages.indices.contains(sectionIndex) == true
                ? session.bookText?.pages[sectionIndex].section
                : session.sectionTitle
        case .epub:
            pdfPage = nil
            cfi = EPUBCFI.make(spineIndex: sectionIndex, start: 0, end: max(quote.count, 1)).value
            sectionTitle = session.epub?.spine.indices.contains(sectionIndex) == true
                ? session.epub?.spine[sectionIndex].title
                : session.sectionTitle
        case .markdown:
            pdfPage = nil
            let anchorID = session.markdown?.sections.indices.contains(sectionIndex) == true
                ? (session.markdown?.sections[sectionIndex].anchorID ?? "")
                : ""
            cfi = MarkdownAnchor.make(sectionIndex: sectionIndex, anchorID: anchorID).rawValue
            sectionTitle = session.markdown?.sections.indices.contains(sectionIndex) == true
                ? session.markdown?.sections[sectionIndex].title
                : session.sectionTitle
        }
        return SelectionContext(
            text: quote,
            page: pdfPage,
            cfi: cfi,
            section: sectionTitle,
            prefix: prefix,
            suffix: suffix,
            sentence: prefix + quote + suffix,
            rects: [],
            ttsStart: nil
        )
    }

    private func extractUniqueTokens(from text: String) -> [String] {
        // Split on whitespace/punctuation while keeping non-Latin scripts (Arabic, Japanese) usable too.
        let words = text.split { ch in
            ch.isWhitespace || ch.isPunctuation || ch.isSymbol || ch.isNewline
        }.map(String.init)
        var seen = Set<String>()
        var out: [String] = []
        for word in words {
            let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 3, trimmed.count <= 24 else { continue }
            // Leave unspaced CJK sentences for the 2-character window fallback so one sentence isn't swallowed whole.
            if trimmed.count > 4, trimmed.unicodeScalars.contains(where: { $0.value >= 0x3000 }) { continue }
            if seen.insert(trimmed.lowercased()).inserted {
                out.append(trimmed)
            }
        }
        return out
    }

    private func countOccurrences(of needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var count = 0
        var start = haystack.startIndex
        while let range = haystack.range(of: needle, range: start..<haystack.endIndex) {
            count += 1
            start = range.upperBound
            if count > 1 { return count }
        }
        return count
    }

    private func addLocalMark(letter: String, session: ReaderSession, window: NSWindow?) {
        let pos = ReadingPosition(
            page: session.isPDF ? session.page : nil,
            zoom: session.zoom,
            cfi: session.isPDF ? nil : session.currentLocation(),
            section: session.sectionTitle
        )
        let winNum = window?.windowNumber ?? 0
        if let mEvent = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: winNum, context: nil, characters: "m", charactersIgnoringModifiers: "m",
            isARepeat: false, keyCode: 46
        ) {
            _ = session.handleMarkEvent(mEvent, documentFocused: true, position: pos)
        }
        if let aEvent = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: winNum, context: nil, characters: letter, charactersIgnoringModifiers: letter,
            isARepeat: false, keyCode: 0
        ) {
            _ = session.handleMarkEvent(aEvent, documentFocused: true, position: pos)
        }
    }

    private func makeWebPaintJSON(highlights: [HighlightEntry]) -> String {
        struct Payload: Encodable {
            let id: String
            let quote: String
            let prefix: String
            let suffix: String
            let color: Int
        }
        let items = highlights.map {
            Payload(id: $0.id, quote: $0.quote, prefix: $0.prefix, suffix: $0.suffix, color: $0.color)
        }
        guard let data = try? JSONEncoder().encode(items) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    private func escapeJS(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }
}

final class CorpusSidecarPartAIntegrationTests: CorpusIntegrationTestBase {
    func testTierSCorpusSidecarPartA() throws { try runTierSCorpus(mode: .sidecar, shard: 0, of: 2) }
}

final class CorpusSidecarPartBIntegrationTests: CorpusIntegrationTestBase {
    func testTierSCorpusSidecarPartB() throws { try runTierSCorpus(mode: .sidecar, shard: 1, of: 2) }
}

final class CorpusFallbackPartAIntegrationTests: CorpusIntegrationTestBase {
    func testTierSCorpusFallbackPartA() throws { try runTierSCorpus(mode: .fallback, shard: 0, of: 2) }
}

final class CorpusFallbackPartBIntegrationTests: CorpusIntegrationTestBase {
    func testTierSCorpusFallbackPartB() throws { try runTierSCorpus(mode: .fallback, shard: 1, of: 2) }
}

final class CorpusVaultPartAIntegrationTests: CorpusIntegrationTestBase {
    func testTierSCorpusVaultPartA() throws { try runTierSCorpus(mode: .vault, shard: 0, of: 2) }
}

final class CorpusVaultPartBIntegrationTests: CorpusIntegrationTestBase {
    func testTierSCorpusVaultPartB() throws { try runTierSCorpus(mode: .vault, shard: 1, of: 2) }
}

final class CorpusIntegrationTests: CorpusIntegrationTestBase {
    func testNewEditionReanchoring() throws {
        try runNewEditionReanchoringSuite()
    }

    func testBrokenBooksFailWithoutSidecarOrCrash() throws {
        try runBrokenBooksSuite()
    }
}
