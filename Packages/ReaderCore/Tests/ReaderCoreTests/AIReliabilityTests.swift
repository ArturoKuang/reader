import XCTest
@testable import ReaderCore
@testable import ReaderModels
@testable import ReaderFormats
@testable import ReaderStorage
@testable import ReaderAI
@testable import ReaderTTS
@testable import ReaderUpdater

final class AIReliabilityTests: XCTestCase {
    func testClaudeInvocationIncludesStrictMCPAndNoSessionPersistence() {
        let inv = ClaudeCommand.invocation(
            executable: "/Users/arturo/.local/bin/claude",
            prompt: CLIWorkspace.prompt,
            workingDirectory: "/tmp/ws"
        )
        XCTAssertTrue(inv.arguments.contains("--no-session-persistence"))
        XCTAssertTrue(inv.arguments.contains("--strict-mcp-config"))
        XCTAssertTrue(inv.arguments.contains("--disable-slash-commands"))
        XCTAssertTrue(inv.arguments.contains("--permission-mode"))
        XCTAssertTrue(inv.arguments.contains("dontAsk"))
        XCTAssertTrue(inv.arguments.contains("--tools"))
        XCTAssertTrue(inv.arguments.contains("Read,Grep,Glob"))
        XCTAssertFalse(inv.arguments.contains("--dangerously-skip-permissions"))
    }

    func testCodexInvocationDoesNotIgnoreUserConfig() {
        let inv = CodexCommand.invocation(
            executable: "/opt/homebrew/bin/codex",
            prompt: "Answer",
            workingDirectory: "/tmp/ws",
            model: "gpt-6.2-sol",
            effort: "low"
        )
        XCTAssertFalse(inv.arguments.contains("--ignore-user-config"))
        XCTAssertTrue(inv.arguments.contains("-m"))
        XCTAssertTrue(inv.arguments.contains("gpt-6.2-sol"))
        XCTAssertTrue(inv.arguments.contains("--sandbox"))
        XCTAssertTrue(inv.arguments.contains("read-only"))
    }

    func testParseCodexExtractsNestedErrorMessageObject() {
        let stdout = """
        {"type":"thread.started"}
        {"type":"turn.failed","error":{"message":"Authentication expired: run codex login"}}
        """
        XCTAssertThrowsError(try CLIOutput.parseCodex(stdout)) { error in
            XCTAssertTrue(AIErrorDiagnostic.displayMessage(for: error).contains("Authentication expired"))
        }
    }

    func testCLIErrorDiagnosticClassifiesStderrBeforeEmptyStdout() throws {
        final class FailingRunner: CommandRunning {
            func run(_ invocation: CLIInvocation, timeout: TimeInterval, onStdout: @escaping (String) -> Void) throws -> CommandResult {
                CommandResult(
                    exitCode: 1,
                    stdout: "",
                    stderr: "Error: Not logged in. Please run `claude login`.\n",
                    timedOut: false,
                    cancelled: false
                )
            }
            func cancel() {}
        }

        var settings = AISettings.default
        settings.defaultProvider = .claudeCLI
        settings.claudeCLIPath = "/fake/claude"
        let router = AIRouter(settings: settings, transport: FakeAITransport(), runner: FailingRunner())
        let book = BookText(title: "Book", pages: [BookPage(marker: "p. 1", text: "Hello world", page: 1)])
        let dir = try temporaryDirectory()

        do {
            _ = try sync {
                try await router.answer(book: book, focus: nil, purpose: .ask("Explain"), cliDirectory: dir, fs: LocalFileSystem())
            }
            XCTFail("Expected auth diagnostic error")
        } catch let diagnostic as AIErrorDiagnostic {
            XCTAssertEqual(diagnostic.kind, .authExpired(provider: .claudeCLI, loginCommand: "claude login"))
            XCTAssertEqual(diagnostic.copyableCommand, "claude login")
            XCTAssertTrue(diagnostic.headline.contains("signed in"))
            XCTAssertTrue(diagnostic.technicalDetail.contains("Not logged in"))
        } catch {
            XCTFail("Expected AIErrorDiagnostic, got \(error)")
        }
    }

    func testMissingKeyAndMissingCLIThrowNeedsSettingsDiagnostic() throws {
        let book = BookText(title: "Book", pages: [BookPage(marker: "p. 1", text: "Hello", page: 1)])
        let dir = try temporaryDirectory()

        let apiRouter = AIRouter(settings: .default, openAIKey: nil, transport: FakeAITransport(), runner: FakeCommandRunner())
        do {
            _ = try sync {
                try await apiRouter.answer(book: book, focus: nil, purpose: .ask("Hi"), provider: .openai, cliDirectory: dir, fs: LocalFileSystem())
            }
            XCTFail("Expected missingKey")
        } catch let diagnostic as AIErrorDiagnostic {
            XCTAssertEqual(diagnostic.kind, .missingKey(provider: .openai))
            XCTAssertTrue(diagnostic.needsSettings)
            XCTAssertTrue(AIErrorDiagnostic.needsSettings(for: diagnostic))
        }

        var cliSettings = AISettings.default
        cliSettings.claudeCLIPath = nil
        let cliRouter = AIRouter(settings: cliSettings, transport: FakeAITransport(), runner: FakeCommandRunner())
        do {
            _ = try sync {
                try await cliRouter.answer(book: book, focus: nil, purpose: .ask("Hi"), provider: .claudeCLI, cliDirectory: dir, fs: LocalFileSystem())
            }
            XCTFail("Expected missingCLI")
        } catch let diagnostic as AIErrorDiagnostic {
            XCTAssertEqual(diagnostic.kind, .missingCLI(provider: .claudeCLI))
            XCTAssertTrue(diagnostic.needsSettings)
        }
    }

    func testCLIStreamParserEmitsToolPhasesAndIncrementalText() {
        let parser = CLIStreamParser(provider: .claudeCLI)
        let chunk1 = "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"tool_use\",\"name\":\"Read\",\"input\":{\"file_path\":\"/tmp/book.txt\"}}]}}\n"
        let chunk2 = "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"Natural selection acts\"}]}}\n"
        let chunk3 = "{\"type\":\"result\",\"is_error\":false,\"result\":\"Natural selection acts on variation (p. 12).\"}\n"

        let e1 = parser.feed(chunk1)
        XCTAssertEqual(e1, [.phase("Reading book.txt…")])

        let e2 = parser.feed(chunk2)
        XCTAssertEqual(e2, [.textDelta("Natural selection acts")])

        let e3 = parser.feed(chunk3)
        XCTAssertEqual(e3, [.textDelta(" on variation (p. 12).")])
    }

    func testAgyStreamParserEmitsToolPhasesAndIncrementalTextWithoutSpuriousNewlines() {
        let parser = CLIStreamParser(provider: .agyCLI)
        let toolChunk = #"{"event":"step_update","step_update":{"step_index":1,"state":"ACTIVE","step_type":"tool","tool_name":"read_file","tool_info":{"name":"read_file","parameters":{"Path":"/tmp/ws/book.txt"}}}}"# + "\n"
        let delta1 = #"{"event":"step_update","step_update":{"step_index":2,"state":"ACTIVE","step_type":"agent_response","text_delta":"Hel"}}"# + "\n"
        let delta2 = #"{"event":"step_update","step_update":{"step_index":2,"state":"DONE","step_type":"agent_response","text_delta":"lo world"}}"# + "\n"
        let resultChunk = #"{"event":"result","result":{"status":"SUCCESS","response":"Hello world (p. 4)."}}"# + "\n"

        XCTAssertEqual(parser.feed(toolChunk), [.phase("Reading book.txt…")])
        XCTAssertEqual(parser.feed(delta1), [.textDelta("Hel")])
        XCTAssertEqual(parser.feed(delta2), [.textDelta("lo world")])
        XCTAssertEqual(parser.feed(resultChunk), [.textDelta(" (p. 4).")])
    }

    func testAgyAuthErrorDiagnosticProvidesAgyLoginCommand() {
        let diagnostic = AIErrorDiagnostic.classifyCLI(
            provider: .agyCLI,
            exitCode: 1,
            stdout: "",
            stderr: "Error: authentication required. Run agy interactively to sign in."
        )
        XCTAssertEqual(diagnostic.kind, .authExpired(provider: .agyCLI, loginCommand: "agy"))
        XCTAssertEqual(diagnostic.copyableCommand, "agy")
    }

    func testMultiTurnPromptAssemblyAndCLIWorkspaceIncludeHistory() throws {
        let book = BookText(title: "Origin", pages: [BookPage(marker: "p. 1", text: "Variation under nature.", page: 1)])
        let history = [
            ConversationTurn(role: .user, text: "What is variation?"),
            ConversationTurn(role: .assistant, text: "Differences among individuals (p. 1)."),
        ]
        let bundle = PromptAssembly.assemble(
            book: book,
            focus: Focus(quote: "Variation", page: 1),
            purpose: .ask("Why does it matter?"),
            history: history,
            tokenBudget: 100_000
        )
        XCTAssertEqual(bundle.messages.count, 3)
        XCTAssertEqual(bundle.messages[0].role, .user)
        XCTAssertTrue(bundle.messages[0].text.contains("What is variation?"))
        XCTAssertEqual(bundle.messages[1].role, .assistant)
        XCTAssertEqual(bundle.messages[1].text, "Differences among individuals (p. 1).")
        XCTAssertEqual(bundle.messages[2].role, .user)
        XCTAssertTrue(bundle.messages[2].text.contains("Why does it matter?"))

        let fs = MemoryFileSystem()
        try CLIWorkspace.write(
            directory: "/ws",
            book: book,
            focus: Focus(quote: "Variation", page: 1),
            question: "Why does it matter?",
            history: history,
            originalBookPath: nil,
            fs: fs
        )
        let focusMD = try fs.readString("/ws/focus.md")
        XCTAssertTrue(focusMD.contains("## Conversation So Far"))
        XCTAssertTrue(focusMD.contains("**Reader:** What is variation?"))
        XCTAssertTrue(focusMD.contains("**Assistant:** Differences among individuals (p. 1)."))
    }

    func testFastLookupRouterMetadataFallbackAndResetCooldowns() throws {
        let runner = FakeCommandRunner()
        runner.enqueue(stdout: "", stderr: "claude rate limited 429", exitCode: 1)
        runner.enqueueCodex(text: #"{"partOfSpeech":"noun","definition":"A swift fallback.","inContext":"Answers when primary fails."}"#)

        let router = FastLookupRouter()
        let candidates = router.candidates(
            agyPath: nil,
            claudePath: "/fake/claude",
            codexPath: "/fake/codex",
            codexSolModel: "gpt-6.2-sol"
        )
        let outcome = try router.lookupWithMetadata(
            word: "fallback",
            sentence: "The fallback succeeded.",
            bookTitle: "Test",
            section: "Ch. 1",
            candidates: candidates,
            workingDirectory: NSTemporaryDirectory(),
            runner: runner
        )
        XCTAssertEqual(outcome.provider, .codexCLI)
        XCTAssertEqual(outcome.fallbackFrom, "Sonnet · low effort")
        XCTAssertEqual(outcome.result.definition, "A swift fallback.")

        let snapBefore = router.snapshot(agyPath: nil, claudePath: "/fake/claude", codexPath: "/fake/codex", codexSolModel: "gpt-6.2-sol")
        XCTAssertNotNil(snapBefore.first(where: { $0.provider == .claudeCLI })?.cooldownUntil)

        router.resetCooldowns()
        let snapAfter = router.snapshot(agyPath: nil, claudePath: "/fake/claude", codexPath: "/fake/codex", codexSolModel: "gpt-6.2-sol")
        XCTAssertNil(snapAfter.first(where: { $0.provider == .claudeCLI })?.cooldownUntil)
    }

    func testEnrichedPATHIncludesNodeVersionManagers() {
        let path = ProcessCommandRunner.enrichedPATH(existing: "/usr/bin:/bin", executable: "/opt/homebrew/bin/codex", home: "/Users/arturo")
        XCTAssertTrue(path.contains("/Users/arturo/.volta/bin"))
        XCTAssertTrue(path.contains("/Users/arturo/.asdf/shims"))
        XCTAssertTrue(path.contains("/Users/arturo/.fnm/current/bin"))
        XCTAssertTrue(path.contains("/Users/arturo/.local/share/mise/shims"))
    }

    func testAIRouterPingUsesFastZeroToolCLI() throws {
        let runner = FakeCommandRunner()
        runner.enqueueClaude(text: "OK")
        var settings = AISettings.default
        settings.claudeCLIPath = "/fake/claude"
        let router = AIRouter(settings: settings, transport: FakeAITransport(), runner: runner)
        let dir = try temporaryDirectory()
        let elapsed = try sync {
            try await router.ping(provider: .claudeCLI, cliDirectory: dir, fs: LocalFileSystem())
        }
        XCTAssertGreaterThanOrEqual(elapsed, 0)
        let inv = try XCTUnwrap(runner.recordedInvocations.first)
        XCTAssertTrue(inv.arguments.contains("--strict-mcp-config"))
        XCTAssertTrue(inv.arguments.contains("--no-session-persistence"))
        XCTAssertTrue(inv.arguments.contains("--tools"))
        XCTAssertFalse(LocalFileSystem().exists(Paths.join(dir, "book.txt")))
    }

    func testAIMarkdownParsesBlocksInlineFormattingAndCitations() {
        let md = """
        ## Key Argument

        Darwin argues **natural selection** works on *small variations* (p. 63) and across generations [p. 65].

        - First point with `code (p. 99)` ignored
        - Second point (pp. 70–72)

        > Quoted claim (p. 12)

        ```swift
        let page = "(p. 100)"
        ```
        """
        let blocks = AIMarkdownParser.parse(md)
        XCTAssertEqual(blocks.count, 5)
        guard case .heading(2, _) = blocks[0] else { return XCTFail("Expected heading") }
        guard case .paragraph(let inlines) = blocks[1] else { return XCTFail("Expected paragraph") }
        XCTAssertTrue(inlines.contains(.bold("natural selection")))
        XCTAssertTrue(inlines.contains(.italic("small variations")))
        XCTAssertTrue(inlines.contains(.pageCitation(page: 63, label: "(p. 63)")))
        XCTAssertTrue(inlines.contains(.pageCitation(page: 65, label: "[p. 65]")))

        guard case .bulletList(let items) = blocks[2] else { return XCTFail("Expected bullet list") }
        XCTAssertEqual(items.count, 2)
        // Citation inside inline code must NOT become a pageCitation.
        XCTAssertTrue(items[0].contains(.code("code (p. 99)")))
        XCTAssertFalse(items[0].contains { if case .pageCitation = $0 { return true }; return false })
        XCTAssertTrue(items[1].contains(.pageCitation(page: 70, label: "(pp. 70–72)")))

        guard case .blockquote(let qInlines) = blocks[3] else { return XCTFail("Expected blockquote") }
        XCTAssertTrue(qInlines.contains(.pageCitation(page: 12, label: "(p. 12)")))

        guard case .codeBlock(let lang, let code) = blocks[4] else { return XCTFail("Expected codeBlock") }
        XCTAssertEqual(lang, "swift")
        XCTAssertTrue(code.contains("(p. 100)"))
    }
}
