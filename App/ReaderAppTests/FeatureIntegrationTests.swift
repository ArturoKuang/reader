import AppKit
import Foundation
import PDFKit
import ReaderCore
import ReaderSync
import ReaderTestSupport
import WebKit
import XCTest
@testable import Reader

final class FeatureIntegrationTests: XCTestCase {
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

    // MARK: - AI with Fakes (Agy CLI, OpenAI, Anthropic, Claude CLI, Codex CLI)

    func testAIQuestionFlowWithHTTPAndCLIFakes() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.books(format: .pdf, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first)
        let quote = try XCTUnwrap(book.expect.quotes?.first)
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "ai-fakes")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        let env = AppEnvironment.current
        let fakeHTTP = try XCTUnwrap(env.fakeHTTPTransport)
        let fakeCLI = try XCTUnwrap(env.fakeCommandRunner)
        _ = try env.secrets.update(account: "openai", secret: "fake-openai-key-for-tests")
        _ = try env.secrets.update(account: "anthropic", secret: "fake-anthropic-key-for-tests")

        var settings = env.settings.load()
        settings.agyCLIPath = "/fake/bin/agy"
        settings.claudeCLIPath = "/fake/bin/claude"
        settings.codexCLIPath = "/fake/bin/codex"
        settings.openAIModel = "gpt-4o-mini"
        settings.anthropicModel = "claude-sonnet-4-20250514"
        env.settings.save(settings)

        let seq = env.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        let session = try XCTUnwrap(doc.session)
        XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: staged.bookFileURL.path, timeout: 20))
        if session.bookText == nil {
            XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.bookTextReady, since: seq, documentPath: staged.bookFileURL.path, timeout: 20))
        }

        let selection = SelectionContext(
            text: quote.quote,
            page: quote.page,
            cfi: nil,
            section: "Chapter 1",
            prefix: quote.prefix,
            suffix: quote.suffix,
            sentence: quote.sentence,
            rects: [],
            ttsStart: nil
        )

        // 0. Agy CLI fake (default provider)
        fakeCLI.reset()
        let agyAnswer = "Agy CLI scripted response for \(quote.quote)."
        fakeCLI.enqueueAgy(text: agyAnswer)
        session.selection = selection
        XCTAssertEqual(session.provider, .agyCLI)
        session.ask(purpose: .ask("Explain via Agy CLI."))
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { !session.asking }, "Agy CLI ask timed out")
        XCTAssertEqual(session.answer, agyAnswer)
        XCTAssertEqual(fakeCLI.recordedInvocations.count, 1)
        let agyInv = try XCTUnwrap(fakeCLI.recordedInvocations.first)
        XCTAssertEqual(agyInv.executable, "/fake/bin/agy")
        XCTAssertTrue(agyInv.arguments.contains("--print"))
        XCTAssertTrue(agyInv.arguments.contains("--output-format"))
        XCTAssertTrue(agyInv.arguments.contains("stream-json"))
        XCTAssertTrue(agyInv.arguments.contains("--disable-slash-commands"))
        XCTAssertTrue(agyInv.arguments.contains("--settings"))
        XCTAssertTrue(agyInv.arguments.contains("--model"))
        XCTAssertTrue(agyInv.arguments.contains("gemini-4-neon"))
        XCTAssertFalse(agyInv.arguments.contains("--dangerously-skip-permissions"))

        // 1. OpenAI HTTP fake
        fakeHTTP.reset()
        let openAIAnswer = "OpenAI scripted explanation of \(quote.quote)."
        fakeHTTP.enqueueOpenAI(text: openAIAnswer)
        session.selection = selection
        session.provider = .openai
        session.ask(purpose: .ask("What does this passage mean?"), provider: .openai)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { !session.asking }, "OpenAI ask timed out")
        XCTAssertEqual(session.answer, openAIAnswer)
        XCTAssertEqual(fakeHTTP.recordedRequests.count, 1)
        let openAIReq = try XCTUnwrap(fakeHTTP.recordedRequests.first)
        XCTAssertTrue(openAIReq.url.contains("openai.com") || openAIReq.url.contains("chat/completions"), "Unexpected OpenAI URL: \(openAIReq.url)")
        XCTAssertEqual(openAIReq.headers["Authorization"], "Bearer fake-openai-key-for-tests")
        let openAIBody = try XCTUnwrap(JSONSerialization.jsonObject(with: openAIReq.body) as? [String: Any])
        XCTAssertEqual(openAIBody["model"] as? String, "gpt-4o-mini")
        let openAIMessages = try XCTUnwrap(openAIBody["messages"] as? [[String: Any]])
        XCTAssertTrue(openAIMessages.contains { ($0["content"] as? String)?.contains("What does this passage mean?") == true })

        session.saveAnswerAsNote()
        XCTAssertTrue(session.notes.contains { $0.body == openAIAnswer && $0.ai }, "OpenAI answer must be stored in notes")

        // 2. Anthropic HTTP fake
        fakeHTTP.reset()
        let anthropicAnswer = "Anthropic scripted explanation of \(quote.quote)."
        fakeHTTP.enqueueAnthropic(text: anthropicAnswer)
        session.selection = selection
        session.provider = .anthropic
        session.ask(purpose: .ask("Summarize the claim."), provider: .anthropic)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { !session.asking }, "Anthropic ask timed out")
        XCTAssertEqual(session.answer, anthropicAnswer)
        XCTAssertEqual(fakeHTTP.recordedRequests.count, 1)
        let anthReq = try XCTUnwrap(fakeHTTP.recordedRequests.first)
        XCTAssertTrue(anthReq.url.contains("anthropic.com") || anthReq.url.contains("/messages"), "Unexpected Anthropic URL: \(anthReq.url)")
        XCTAssertEqual(anthReq.headers["x-api-key"], "fake-anthropic-key-for-tests")
        let anthBody = try XCTUnwrap(JSONSerialization.jsonObject(with: anthReq.body) as? [String: Any])
        XCTAssertEqual(anthBody["model"] as? String, "claude-sonnet-4-20250514")
        let anthMessages = try XCTUnwrap(anthBody["messages"] as? [[String: Any]])
        XCTAssertTrue(anthMessages.contains { ($0["content"] as? String)?.contains("Summarize the claim.") == true })

        // 3. Claude CLI fake
        fakeCLI.reset()
        let claudeAnswer = "Claude CLI scripted response for \(quote.quote)."
        fakeCLI.enqueueClaude(text: claudeAnswer)
        session.selection = selection
        session.provider = .claudeCLI
        session.ask(purpose: .ask("Explain via Claude CLI."), provider: .claudeCLI)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { !session.asking }, "Claude CLI ask timed out")
        XCTAssertEqual(session.answer, claudeAnswer)
        XCTAssertEqual(fakeCLI.recordedInvocations.count, 1)
        let claudeInv = try XCTUnwrap(fakeCLI.recordedInvocations.first)
        XCTAssertEqual(claudeInv.executable, "/fake/bin/claude")
        XCTAssertTrue(claudeInv.arguments.contains("--print"))
        XCTAssertTrue(claudeInv.arguments.contains("--output-format"))
        XCTAssertTrue(claudeInv.arguments.contains("stream-json"))
        XCTAssertTrue(claudeInv.arguments.contains("--tools"))
        XCTAssertTrue(claudeInv.arguments.contains("Read,Grep,Glob"))
        XCTAssertTrue(claudeInv.arguments.contains("--permission-mode"))
        XCTAssertTrue(claudeInv.arguments.contains("dontAsk"))
        XCTAssertFalse(claudeInv.arguments.contains("--dangerously-skip-permissions"))

        // 4. Codex CLI fake
        fakeCLI.reset()
        let codexAnswer = "Codex CLI scripted response for \(quote.quote)."
        fakeCLI.enqueueCodex(text: codexAnswer)
        session.selection = selection
        session.provider = .codexCLI
        session.ask(purpose: .ask("Explain via Codex CLI."), provider: .codexCLI)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { !session.asking }, "Codex CLI ask timed out")
        XCTAssertEqual(session.answer, codexAnswer)
        XCTAssertEqual(fakeCLI.recordedInvocations.count, 1)
        let codexInv = try XCTUnwrap(fakeCLI.recordedInvocations.first)
        XCTAssertEqual(codexInv.executable, "/fake/bin/codex")
        XCTAssertEqual(codexInv.arguments.first, "exec")
        XCTAssertTrue(codexInv.arguments.contains("--sandbox"))
        XCTAssertTrue(codexInv.arguments.contains("read-only"))

        session.saveAnswerAsNote()
        XCTAssertTrue(session.notes.contains { $0.body == codexAnswer && $0.ai }, "CLI answer must be stored in notes")
        try session.saveNow()

        try staged.hashGuard.verify()
        AppTestHarness.closeDocument(doc, windowController: wc)
    }

    // MARK: - Vault External Edit

    func testVaultExternalEditWinsAndPreservesHandWrittenText() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.books(format: .pdf, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first)
        let quote = try XCTUnwrap(book.expect.quotes?.first)
        let staged = try AppTestHarness.stageBook(book, mode: .vault, paths: paths, caseName: "vault-external-edit")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        let env = AppEnvironment.current
        let seq = env.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        let session = try XCTUnwrap(doc.session)
        XCTAssertTrue(session.usesVault && session.writesToVault)
        XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: staged.bookFileURL.path, timeout: 20))

        // Create a highlighted note and flush to vault.
        session.selection = SelectionContext(
            text: quote.quote,
            page: quote.page,
            cfi: nil,
            section: "Chapter 1",
            prefix: quote.prefix,
            suffix: quote.suffix,
            sentence: quote.sentence,
            rects: [],
            ttsStart: nil
        )
        let originalBody = "Original Reader note text"
        session.addNote(body: originalBody)
        wc.notePopover.closeIfShown()
        try session.saveNow()

        let bookFolder = try XCTUnwrap(session.bookFolder)
        let notesDir = Paths.join(bookFolder, session.vaultNotesFolder)
        let noteFiles = try env.fs.list(notesDir).filter { $0.hasSuffix(".md") }.sorted()
        let notePath = try XCTUnwrap(noteFiles.first.map { Paths.join(notesDir, $0) })
        let writtenBefore = try env.fs.readString(notePath)
        XCTAssertTrue(writtenBefore.contains(originalBody))

        // Externally add hand-written prose around the owned block AND edit the owned block's body.
        let handHeader = "# Personal Marginalia\n\nThis paragraph belongs solely to the user — Unicode café 42.\n\n"
        let handFooter = "\n\n## Trailing Thoughts\n- Unrelated hand-written bullet\n"
        let externalBody = "Edited externally in Obsidian"
        let modified = handHeader + writtenBefore.replacingOccurrences(of: originalBody, with: externalBody) + handFooter
        try env.fs.writeString(notePath, modified)

        // Save/sync from Reader; VaultCoordinator detects disk change, merges, and external edit wins.
        try session.saveNow()

        XCTAssertTrue(
            session.notes.contains { $0.body == externalBody },
            "External edit to owned block should win in session.notes; got: \(session.notes.map(\.body))"
        )
        let diskAfter = try env.fs.readString(notePath)
        XCTAssertTrue(diskAfter.hasPrefix(handHeader), "Hand-written header must remain byte-for-byte identical")
        XCTAssertTrue(diskAfter.hasSuffix(handFooter), "Hand-written footer must remain byte-for-byte identical")
        XCTAssertTrue(diskAfter.contains(externalBody), "External edit inside owned block must persist on disk")

        try staged.hashGuard.verify()
        AppTestHarness.closeDocument(doc, windowController: wc)
    }

    // MARK: - Read Aloud (System Voice)

    @MainActor
    func testReadAloudSystemVoiceFirstAudioAndAdvance() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        // Use a multi-page PDF with multiple sentences so TTS produces multiple segments.
        let book = try XCTUnwrap(manifest.books(format: .pdf, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first)
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "read-aloud")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        let env = AppEnvironment.current
        XCTAssertEqual(env.tts, .systemOnly, "Test mode without READER_TEST_KOKORO_MODELS must use systemOnly TTS")

        let seqOpen = env.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        let session = try XCTUnwrap(doc.session)
        XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seqOpen, documentPath: staged.bookFileURL.path, timeout: 20))
        if session.bookText == nil {
            XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.bookTextReady, since: seqOpen, documentPath: staged.bookFileURL.path, timeout: 20))
        }

        let pane = try XCTUnwrap(wc.activePaneController)
        var initialSegment: Int?
        var initialOffset: Int?
        var observedAdvance = false
        var observedPositions: [(segment: Int, offset: Int, elapsed: Double)] = []

        // Fast rate so sentences advance quickly during the test.
        wc.tts.setRateMultiplier(2.5)
        let prevOnStateChange = wc.tts.onStateChange
        wc.tts.onStateChange = { state in
            prevOnStateChange?(state)
            if state.status == .playing {
                let seg = wc.tts.segmentIndex
                let off = wc.tts.utf16Offset
                observedPositions.append((seg, off, state.elapsed))
                if initialSegment == nil {
                    initialSegment = seg
                    initialOffset = off
                } else if seg > (initialSegment ?? 0) {
                    observedAdvance = true
                }
            }
        }

        let seqTTS = env.signals.latestSeq
        wc.startReading(.viewport, in: pane, key: nil)

        guard let firstAudio = AppTestHarness.waitForSignal(
            ReaderSignals.ttsFirstAudio,
            since: seqTTS,
            documentPath: staged.bookFileURL.path,
            timeout: 15
        ) else {
            AppTestHarness.failWithEvidence(
                caseName: "read-aloud",
                bookID: book.id,
                storageMode: "sidecar",
                step: "tts.firstAudio",
                expected: "reader.tts.firstAudio within 15s",
                actual: "timed out; tts.state=\(wc.tts.state)",
                scratchDir: staged.caseDir,
                window: wc.window
            )
            return
        }
        XCTAssertEqual(firstAudio.info["engine"], "system")

        let startSeg = wc.tts.segmentIndex
        let startSentenceRects = wc.pdfController?.ttsOverlay.highlight?.sentence ?? []
        let advanced = AppTestHarness.waitUntil(timeout: 15) {
            if observedAdvance || wc.tts.segmentIndex > startSeg { return true }
            let nowRects = wc.pdfController?.ttsOverlay.highlight?.sentence ?? []
            if !startSentenceRects.isEmpty && !nowRects.isEmpty && nowRects != startSentenceRects { return true }
            return false
        }
        XCTAssertTrue(
            advanced,
            "Read Aloud highlighted sentence should advance after firstAudio (startSeg=\(startSeg), endSeg=\(wc.tts.segmentIndex), startOff=\(String(describing: initialOffset)), endOff=\(wc.tts.utf16Offset), observations=\(observedPositions.count))"
        )

        wc.tts.stop()
        XCTAssertFalse(wc.tts.isActive, "TTS must stop cleanly")

        try staged.hashGuard.verify()
        AppTestHarness.closeDocument(doc, windowController: wc)
    }

    // MARK: - Markdown Live Reload

    func testMarkdownLiveReloadWithinTwoSeconds() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.books(format: .markdown, tier: .small, platform: .mac, opens: true).first)
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "markdown-live-reload")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        let env = AppEnvironment.current
        let seq = env.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: staged.bookFileURL.path, timeout: 20))

        let webVC = try XCTUnwrap(wc.webController)
        let webView = try XCTUnwrap(webVC.webView)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { webVC.spineLoaded })

        let sentinel = "LIVE_RELOAD_SENTINEL_\(UUID().uuidString.prefix(12))"
        let original = try String(contentsOf: staged.bookFileURL, encoding: .utf8)
        let updated = original + "\n\n## Reloaded Section\n\n\(sentinel)\n"
        try updated.write(to: staged.bookFileURL, atomically: true, encoding: .utf8)

        let reloaded = AppTestHarness.waitUntil(timeout: 2.0) {
            let text = (try? AppTestHarness.evaluateJS("document.body.innerText", in: webView, timeout: 0.5)) as? String ?? ""
            return text.contains(sentinel)
        }
        if !reloaded {
            let actualText = (try? AppTestHarness.evaluateJS("document.body.innerText", in: webView, timeout: 1.0)) as? String ?? "<unreadable>"
            AppTestHarness.failWithEvidence(
                caseName: "markdown-live-reload",
                bookID: book.id,
                storageMode: "sidecar",
                step: "markdown.liveReload",
                expected: "WKWebView body contains '\(sentinel)' within 2s",
                actual: "body tail='\(actualText.suffix(200))'",
                scratchDir: staged.caseDir,
                window: wc.window
            )
            return
        }

        AppTestHarness.closeDocument(doc, windowController: wc)
    }

    // MARK: - Sidecar Unreadable Block Preservation & External Edit Merge

    func testSidecarPreservesDamagedAnchorAndMergesExternalEditsOnSave() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.book(id: "pdf-text-10p"))
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "sidecar-preserve-merge")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        let bookData = try Data(contentsOf: staged.bookFileURL)
        let fp = SHA256.fingerprint(bookData)
        let sidecarDir = staged.bookFileURL.deletingPathExtension().appendingPathExtension("reader")
        try FileManager.default.createDirectory(at: sidecarDir, withIntermediateDirectories: true)
        let notesPath = sidecarDir.appendingPathComponent("notes.md")
        let initialNotes = """
        ---
        reader: notes
        version: 1
        document: \(staged.bookFileURL.lastPathComponent)
        fingerprint: \(fp)
        ---

        # Notes · \(staged.bookFileURL.deletingPathExtension().lastPathComponent)

        ## p. 1
        <!-- reader {"id":"n_damaged", broken json -->
        > damaged anchor quote

        Preserve this hand-written note body verbatim.

        ## p. 2
        <!-- reader {"id":"n_orig","page":2,"prefix":"","quote":"original quote","suffix":""} -->
        > original quote

        Original note text.
        """
        try initialNotes.write(to: notesPath, atomically: true, encoding: .utf8)

        let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        let session = try XCTUnwrap(doc.session)
        XCTAssertNotNil(session.notice, "Opening sidecar with damaged anchor must surface a warning notice")
        XCTAssertEqual(session.notes.map(\.id), ["n_orig"])

        // Edit n_orig externally on disk while the book is open, AND add a local note in Reader.
        let externallyEdited = initialNotes.replacingOccurrences(of: "Original note text.", with: "Edited outside Reader.")
        try externallyEdited.write(to: notesPath, atomically: true, encoding: .utf8)

        session.package.notes.notes.append(
            NoteEntry(id: "n_local", page: 3, quote: "local quote", prefix: "", suffix: "", body: "Added in Reader.")
        )
        try session.saveNow()

        let savedText = try String(contentsOf: notesPath, encoding: .utf8)
        XCTAssertTrue(savedText.contains("<!-- reader {\"id\":\"n_damaged\", broken json -->\n> damaged anchor quote\n\nPreserve this hand-written note body verbatim."), "Damaged anchor block must survive save verbatim")
        XCTAssertTrue(savedText.contains("Edited outside Reader."), "External edit to untouched note must win on save")
        XCTAssertTrue(savedText.contains("Added in Reader."), "Local note added in Reader must also be saved")
        XCTAssertEqual(session.notes.first(where: { $0.id == "n_orig" })?.body, "Edited outside Reader.")
        XCTAssertEqual(session.notes.first(where: { $0.id == "n_local" })?.body, "Added in Reader.")

        // External bookmark edit in state.json must survive a quiet scroll/zoom view save.
        let statePath = sidecarDir.appendingPathComponent("state.json")
        var diskState = try JSONDecoder().decode(ViewState.self, from: Data(contentsOf: statePath))
        diskState.bookmarks.append(Bookmark(id: "b_ext", page: 4, title: "External Bookmark"))
        let stateEncoder = JSONEncoder()
        stateEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try stateEncoder.encode(diskState).write(to: statePath, options: .atomic)

        session.viewRestorePending = false
        session.page = 5
        session.saveViewNow()
        let savedState = try JSONDecoder().decode(ViewState.self, from: Data(contentsOf: statePath))
        XCTAssertEqual(savedState.page, 5)
        XCTAssertTrue(savedState.bookmarks.contains(where: { $0.id == "b_ext" && $0.title == "External Bookmark" }), "Quiet view save must not overwrite external bookmark edit")
        XCTAssertTrue(session.package.state.bookmarks.contains(where: { $0.id == "b_ext" }))

        try staged.hashGuard.verify()
        AppTestHarness.closeDocument(doc, windowController: wc)
    }

    // MARK: - AI Redesign Reliability (Multi-turn, Focus Divergence, Diagnostics, Cached Lookup, Suggest Note)

    func testAIRedesignMultiTurnFocusDivergenceDiagnosticsCachedLookupAndSuggestNote() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.books(format: .pdf, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first)
        let quote = try XCTUnwrap(book.expect.quotes?.first)
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "ai-redesign")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        let env = AppEnvironment.current
        let fakeHTTP = try XCTUnwrap(env.fakeHTTPTransport)
        let fakeCLI = try XCTUnwrap(env.fakeCommandRunner)
        _ = try env.secrets.update(account: "openai", secret: "fake-openai-key")
        var settings = env.settings.load()
        settings.agyCLIPath = "/fake/bin/agy"
        settings.claudeCLIPath = "/fake/bin/claude"
        settings.codexCLIPath = "/fake/bin/codex"
        settings.defaultProvider = .openai
        settings.fastLookupEnabled = true
        settings.suggestedNotes = true
        env.settings.save(settings)
        FastLookupRouter.shared.resetCooldowns()

        let seq = env.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        let session = try XCTUnwrap(doc.session)
        XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: staged.bookFileURL.path, timeout: 20))
        if session.bookText == nil {
            XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.bookTextReady, since: seq, documentPath: staged.bookFileURL.path, timeout: 20))
        }

        let sel1 = SelectionContext(
            text: quote.quote,
            page: quote.page,
            cfi: nil,
            section: "Chapter 1",
            prefix: quote.prefix,
            suffix: quote.suffix,
            sentence: quote.sentence,
            rects: [],
            ttsStart: nil
        )
        let sel2 = SelectionContext(
            text: "A completely different second passage.",
            page: quote.page,
            cfi: nil,
            section: "Chapter 1",
            prefix: "",
            suffix: "",
            sentence: "A completely different second passage.",
            rects: [],
            ttsStart: nil
        )

        // 1. Force-opening Ask AI expands a collapsed inspector even when reader.openInspector is false.
        let prevOpenInspector = UserDefaults.standard.object(forKey: "reader.openInspector")
        defer {
            if let prevOpenInspector {
                UserDefaults.standard.set(prevOpenInspector, forKey: "reader.openInspector")
            } else {
                UserDefaults.standard.removeObject(forKey: "reader.openInspector")
            }
        }
        UserDefaults.standard.set(false, forKey: "reader.openInspector")
        session.panelVisible = false
        wc.applyChrome()
        session.openAskAI()
        XCTAssertTrue(session.panelVisible)
        XCTAssertEqual(session.panelTab, .askAI)

        // 2. Single source of truth askTarget + multi-turn history + non-destructive selection divergence.
        fakeHTTP.reset()
        fakeHTTP.enqueueOpenAI(text: "First answer citing (p. 1).")
        fakeHTTP.enqueueOpenAI(text: "Follow-up answer building on turn 1.")
        session.selection = sel1
        session.askTarget = .provider(.openai)
        session.question = "What is the main point?"
        session.askCurrentQuestion()
        XCTAssertEqual(session.question, "", "Composer must clear immediately on send")
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { !session.asking }, "Turn 1 timed out")
        XCTAssertEqual(session.askTurns.count, 1)

        // Changing live selection must NOT wipe the conversation; it produces .diverged state.
        session.selection = sel2
        if case .diverged(let threadFocus, _, let live) = session.askFocusState {
            XCTAssertEqual(threadFocus.text, sel1.text)
            XCTAssertEqual(live.text, sel2.text)
        } else {
            XCTFail("Expected AskFocusState.diverged, got \(session.askFocusState)")
        }
        XCTAssertEqual(session.askTurns.count, 1)

        // Follow-up turn sends prior conversation history in OpenAI messages array.
        session.question = "Tell me more."
        session.askCurrentQuestion()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { !session.asking }, "Turn 2 timed out")
        XCTAssertEqual(session.askTurns.count, 2)
        let secondReq = try XCTUnwrap(fakeHTTP.recordedRequests.last)
        let secondBody = try XCTUnwrap(JSONSerialization.jsonObject(with: secondReq.body) as? [String: Any])
        let secondMsgs = try XCTUnwrap(secondBody["messages"] as? [[String: Any]])
        XCTAssertTrue(secondMsgs.contains { ($0["role"] as? String) == "assistant" && (($0["content"] as? String)?.contains("First answer citing (p. 1).") == true) })

        // Explicit switch resets thread onto sel2 cleanly.
        session.switchAskFocusToLiveSelection()
        XCTAssertTrue(session.askTurns.isEmpty)
        XCTAssertEqual(session.askFocusState.activeFocus?.text, sel2.text)

        // 3. CLI auth failure surfaces structured AIErrorDiagnostic with copyable login command.
        fakeCLI.reset()
        fakeCLI.enqueue(stdout: "", stderr: "Error: Not logged in. Please run `claude login`.", exitCode: 1)
        session.askTarget = .provider(.claudeCLI)
        session.askUsingActiveTarget(purpose: .explainSimply)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { !session.asking }, "CLI auth error turn timed out")
        let failedTurn = try XCTUnwrap(session.askTurns.last)
        if case .failed(let diagnostic, _) = failedTurn.status {
            XCTAssertEqual(diagnostic.copyableCommand, "claude login")
        } else {
            XCTFail("Expected failed turn with AIErrorDiagnostic, got \(failedTurn.status)")
        }

        // 4. Cached 0ms Lookup recall + Ask AI handoff.
        fakeCLI.reset()
        fakeCLI.enqueueClaude(text: #"{"partOfSpeech":"noun","definition":"A swift fox.","inContext":"Refers to the fox in this passage."}"#)
        session.selection = sel1
        session.lookUp()
        guard case .dictionary = session.lookup?.status else {
            return XCTFail("Look Up must show a local result before any provider runs")
        }
        XCTAssertTrue(fakeCLI.recordedInvocations.isEmpty)
        let occurrences = session.words.flatMap(\.lookups).count
        session.refreshLookup()
        XCTAssertEqual(session.words.flatMap(\.lookups).count, occurrences)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) {
            if case .ready = session.lookup?.status { return true }
            return false
        }, "First lookup timed out")
        XCTAssertEqual(fakeCLI.recordedInvocations.count, 1)

        // Looking up the same word again hits 0ms cached recall without spawning a new CLI call.
        session.lookUp()
        if case .cached = session.lookup?.status {
            // Expected
        } else {
            XCTFail("Expected 0ms cached lookup status, got \(String(describing: session.lookup?.status))")
        }
        XCTAssertEqual(fakeCLI.recordedInvocations.count, 1)

        // Handoff to Ask AI opens inspector with prefilled prompt and pinned passage.
        session.handoffLookupToAskAI()
        XCTAssertNil(session.lookup)
        XCTAssertEqual(session.panelTab, .askAI)
        XCTAssertTrue(session.question.contains("used in this passage?"))
        XCTAssertTrue(session.askFocusPinned)

        // 5. Opt-in NotePopover suggestNote flow.
        fakeHTTP.reset()
        fakeHTTP.enqueueOpenAI(text: "Concise drafted reading note.")
        session.askTarget = .provider(.openai)
        var draftStates: [NoteSuggestionState] = []
        session.suggestNote(quote: sel1.text, page: sel1.page, section: sel1.section) { state in
            draftStates.append(state)
        }
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) {
            draftStates.contains {
                if case .ready(let draft, _) = $0 { return draft == "Concise drafted reading note." }
                return false
            }
        }, "suggestNote did not reach .ready state")

        try staged.hashGuard.verify()
        AppTestHarness.closeDocument(doc, windowController: wc)
    }

    // MARK: - Show Notes in Margin (PDF, EPUB, Markdown)

    func testPDFShowNotesInMarginToggleAndScrollCleanup() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.book(id: "pdf-text-10p"))
        let quote = try XCTUnwrap(book.expect.quotes?.first)
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "pdf-margin-notes")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        let seq = AppEnvironment.current.signals.latestSeq
        let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        let session = try XCTUnwrap(doc.session)
        let pdf = try XCTUnwrap(wc.pdfController)
        XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: seq, documentPath: staged.bookFileURL.path, timeout: 20))

        let notePage = quote.page ?? 1
        // First draw precedes the opening fit/restore. Don't race it or treat a
        // transiently empty overlay during PDFKit navigation as the destination.
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) {
            pdf.didFinishOpeningLayout && !session.viewRestorePending
        })
        let document = try XCTUnwrap(pdf.pdfView.document)
        func arrived(at page: Int) -> Bool {
            pdf.view.layoutSubtreeIfNeeded()
            return pdf.pdfView.currentPage === document.page(at: page - 1)
        }
        let selection = SelectionContext(
            text: quote.quote,
            page: notePage,
            cfi: nil,
            section: nil,
            prefix: quote.prefix,
            suffix: quote.suffix,
            sentence: quote.sentence,
            rects: [],
            ttsStart: nil
        )
        session.addNote(to: selection, body: "Margin note on page \(notePage) verifying card layout and scroll cleanup.", ai: false, provider: nil)
        wc.reveal(ReadingPosition(page: notePage))
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) {
            guard arrived(at: notePage) else { return false }
            return pdf.overlay.visibleGlyphCount == 1 && pdf.overlay.visibleCardCount == 0
        }, "Expected 1 glyph and 0 margin cards while Show Notes in Margin is off")

        // Turn Show Notes in Margin ON.
        wc.showMarginNotes(nil)
        XCTAssertTrue(session.showMarginNotes)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) {
            pdf.view.layoutSubtreeIfNeeded()
            return pdf.overlay.visibleCardCount == 1 && pdf.overlay.visibleGlyphCount == 0
        }, "Expected 1 margin card and 0 glyphs while Show Notes in Margin is on")
        XCTAssertLessThan(pdf.pdfView.frame.maxX, pdf.view.bounds.maxX - 100, "Expected dedicated PDF margin gutter")
        XCTAssertEqual(pdf.overlay.currentRailState, .populated(visibleNoteCount: 1))

        // Scroll away to a distant page with no notes; stale cards and glyphs must be removed
        // and the rail must transition to the explicit `.emptyPage` state.
        let distantPage = notePage >= 5 ? 1 : min(session.pageCount, notePage + 5)
        wc.reveal(ReadingPosition(page: distantPage))
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) {
            guard arrived(at: distantPage) else { return false }
            return pdf.overlay.visibleCardCount == 0 && pdf.overlay.visibleGlyphCount == 0
        }, "Expected stale PDF margin cards and glyphs to disappear when scrolling away")
        if case .emptyPage(let bookNoteCount, _) = pdf.overlay.currentRailState {
            XCTAssertEqual(bookNoteCount, 1)
        } else {
            XCTFail("Expected .emptyPage rail state on unannotated page, got \(pdf.overlay.currentRailState)")
        }

        // Return to the annotated page; card reappears.
        wc.reveal(ReadingPosition(page: notePage))
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) {
            guard arrived(at: notePage) else { return false }
            return pdf.overlay.visibleCardCount == 1
        }, "Expected margin card to reappear when returning to annotated page")

        // Regression test for scroll-wheel responder-chain recursion crash:
        // dispatching scrollWheel to PDFView, MarginContainerView, and MarginRailView must never recurse.
        if let cgScroll = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -12, wheel2: 8, wheel3: 0),
           let scrollEvent = NSEvent(cgEvent: cgScroll) {
            pdf.pdfView.scrollWheel(with: scrollEvent)
            pdf.view.scrollWheel(with: scrollEvent)
            pdf.marginRail.scrollWheel(with: scrollEvent)
        }

        // Turn Show Notes in Margin OFF; card disappears, glyph returns, gutter closes.
        wc.showMarginNotes(nil)
        XCTAssertFalse(session.showMarginNotes)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) {
            pdf.view.layoutSubtreeIfNeeded()
            return pdf.overlay.visibleCardCount == 0 && pdf.overlay.visibleGlyphCount == 1
        }, "Expected margin card to clear and glyph to return when toggled off")
        XCTAssertEqual(pdf.overlay.currentRailState, .off)
        XCTAssertEqual(pdf.pdfView.frame.maxX, pdf.view.bounds.maxX, accuracy: 2.0)

        try staged.hashGuard.verify()
        AppTestHarness.closeDocument(doc, windowController: wc)
    }

    func testWebShowNotesInMarginEPUBAndMarkdown() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()

        // 1. EPUB
        let epubBook = try XCTUnwrap(manifest.book(id: "epub-v3-nav"))
        let epubQuote = try XCTUnwrap(epubBook.expect.quotes?.first)
        let stagedEPUB = try AppTestHarness.stageBook(epubBook, mode: .sidecar, paths: paths, caseName: "epub-margin-notes")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            stagedEPUB.cleanup()
        }

        let epubSeq = AppEnvironment.current.signals.latestSeq
        let (epubDoc, epubWC) = try AppTestHarness.openDocument(at: stagedEPUB.openURL, timeout: 20)
        let epubSession = try XCTUnwrap(epubDoc.session)
        let epubWeb = try XCTUnwrap(epubWC.webController)
        XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: epubSeq, documentPath: stagedEPUB.bookFileURL.path, timeout: 20))

        // Empty state: toggling Show Notes in Margin on before any notes exist renders quiet empty cue.
        epubWC.showMarginNotes(nil)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) {
            Self.evalInt(epubWeb.webView, "document.querySelectorAll('.reader-margin-empty').length") == 1
        }, "Expected quiet empty state in EPUB margin rail when no notes exist")
        epubWC.showMarginNotes(nil)

        let epubNoteBody = "EPUB margin card body 7742 https://example.org/unbroken-long-reference-token-for-wrap-check-0123456789"
        epubSession.addNote(
            to: SelectionContext(
                text: epubQuote.quote,
                page: nil,
                cfi: nil,
                section: nil,
                prefix: epubQuote.prefix,
                suffix: epubQuote.suffix,
                sentence: epubQuote.sentence,
                rects: [],
                ttsStart: nil
            ),
            body: epubNoteBody,
            ai: false,
            provider: nil
        )

        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) {
            Self.evalInt(epubWeb.webView, "document.querySelectorAll('.reader-glyph').length") == 1
                && Self.evalInt(epubWeb.webView, "document.querySelectorAll('.reader-margin-note').length") == 0
        }, "Expected 1 glyph and 0 margin cards in EPUB when off")

        epubWC.showMarginNotes(nil)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) {
            Self.evalInt(epubWeb.webView, "document.querySelectorAll('.reader-margin-note').length") == 1
                && Self.evalInt(epubWeb.webView, "document.querySelectorAll('.reader-margin-empty').length") == 0
        }, "Expected 1 margin card and no empty cue in EPUB when Show Notes in Margin is toggled on")

        // Hostile unbroken URL must wrap without causing horizontal overflow.
        let noHorizontalOverflow = Self.evalBool(epubWeb.webView, "document.documentElement.scrollWidth <= document.documentElement.clientWidth + 1")
        XCTAssertEqual(noHorizontalOverflow, true, "Unbroken URL in margin note must not cause horizontal overflow")

        // Margin cards live outside document.body so body text, Find, and TTS stay untouched.
        let epubBodyHasNote = Self.evalBool(epubWeb.webView, "(document.body ? document.body.innerText : '').includes('\(epubNoteBody)')")
        XCTAssertEqual(epubBodyHasNote, false, "Margin note card text must stay outside document.body")

        epubWC.showMarginNotes(nil)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) {
            Self.evalInt(epubWeb.webView, "document.querySelectorAll('.reader-margin-note').length") == 0
        }, "Expected 0 margin cards in EPUB when toggled off")

        try stagedEPUB.hashGuard.verify()
        AppTestHarness.closeDocument(epubDoc, windowController: epubWC)

        // 2. Markdown (including live reload preservation)
        let mdBook = try XCTUnwrap(manifest.book(id: "markdown-journal"))
        let mdQuote = try XCTUnwrap(mdBook.expect.quotes?.first)
        let stagedMD = try AppTestHarness.stageBook(mdBook, mode: .sidecar, paths: paths, caseName: "md-margin-notes")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            stagedMD.cleanup()
        }

        let mdSeq = AppEnvironment.current.signals.latestSeq
        let (mdDoc, mdWC) = try AppTestHarness.openDocument(at: stagedMD.openURL, timeout: 20)
        let mdSession = try XCTUnwrap(mdDoc.session)
        let mdWeb = try XCTUnwrap(mdWC.webController)
        XCTAssertNotNil(AppTestHarness.waitForSignal(ReaderSignals.pageFirstDrawn, since: mdSeq, documentPath: stagedMD.bookFileURL.path, timeout: 20))

        let mdNoteBody = "Markdown margin card body 9183"
        mdSession.addNote(
            to: SelectionContext(
                text: mdQuote.quote,
                page: nil,
                cfi: nil,
                section: nil,
                prefix: mdQuote.prefix,
                suffix: mdQuote.suffix,
                sentence: mdQuote.sentence,
                rects: [],
                ttsStart: nil
            ),
            body: mdNoteBody,
            ai: false,
            provider: nil
        )
        mdWC.showMarginNotes(nil)

        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) {
            Self.evalInt(mdWeb.webView, "document.querySelectorAll('.reader-margin-note').length") == 1
        }, "Expected 1 margin card in Markdown when Show Notes in Margin is on")

        // Live reload must preserve the active margin card.
        mdWeb.reloadMarkdown(mdSession.bookData)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) {
            Self.evalInt(mdWeb.webView, "document.querySelectorAll('.reader-margin-note').length") == 1
        }, "Expected Markdown margin card to survive live reload")

        mdWC.showMarginNotes(nil)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) {
            Self.evalInt(mdWeb.webView, "document.querySelectorAll('.reader-margin-note').length") == 0
        }, "Expected 0 margin cards in Markdown when toggled off")

        try stagedMD.hashGuard.verify()
        AppTestHarness.closeDocument(mdDoc, windowController: mdWC)
    }

    private static func evalInt(_ webView: WKWebView?, _ script: String) -> Int? {
        guard let webView else { return nil }
        var done = false
        var value: Int?
        webView.evaluateJavaScript(script) { result, _ in
            value = (result as? NSNumber)?.intValue
            done = true
        }
        let deadline = Date().addingTimeInterval(2.0)
        while !done && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        return value
    }

    private static func evalBool(_ webView: WKWebView?, _ script: String) -> Bool? {
        guard let webView else { return nil }
        var done = false
        var value: Bool?
        webView.evaluateJavaScript(script) { result, _ in
            value = result as? Bool
            done = true
        }
        let deadline = Date().addingTimeInterval(2.0)
        while !done && Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        return value
    }
}
