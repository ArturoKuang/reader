import Foundation
import ReaderCore
import XCTest

final class LearningPromptsTests: XCTestCase {
    func testStage1PromptNeverContainsReaderDraft() {
        let passage = "Natural selection acts on heritable variation whenever more offspring are born than can survive."
        let draft = "UNIQUE_DRAFT_SENTINEL_ONLY_THE_STRONGEST_FIGHT"
        let stage1 = LearningPrompts.honestCheckStage1Prompt(passage: passage, section: "Chapter 3")
        XCTAssertFalse(stage1.contains(draft))
        XCTAssertTrue(stage1.contains(passage))

        let rubric = BlindRubric(claims: [
            BlindRubricClaim(id: "c1", claim: "Acts on heritable variation", quote: "heritable variation", trap: "Confusing with acquired strength")
        ])
        let stage2 = LearningPrompts.honestCheckStage2Prompt(passage: passage, rubric: rubric, draft: draft)
        XCTAssertTrue(stage2.contains(draft))
        XCTAssertTrue(stage2.contains("Never flatter"))
    }

    func testParserHandlesMarkdownFencesAndExtractsClaimsAndGaps() throws {
        let fenced = """
        Here is the rubric:
        ```json
        {"claims":[{"id":"c1","claim":"Variation is heritable","quote":"heritable variation","trap":"strength"},{"id":"c2","claim":"Superfecundity creates pressure","quote":"more offspring are born","trap":"omission"}],"twist":{"prompt":"Change one thing: suppose resources were infinite.","quote":"more offspring are born"}}
        ```
        """
        let rubric = try LearningPromptParser.parseRubric(fenced)
        XCTAssertEqual(rubric.claims.count, 2)
        XCTAssertEqual(rubric.twist?.prompt, "Change one thing: suppose resources were infinite.")

        let evalJSON = """
        {"evaluations":[{"id":"c1","status":"inverted","readerPhrase":"strongest win","explanation":"Says strongest rather than heritable fit."},{"id":"c2","status":"missing","readerPhrase":null,"explanation":"Omits excess births."}]}
        """
        let result = try LearningPromptParser.parseHonestCheckEvaluations(
            evalJSON,
            rubric: rubric,
            draft: "Only the strongest win.",
            passageQuote: "heritable variation",
            providerLabel: "Fake",
            now: 123
        )
        XCTAssertEqual(result.holds.count, 0)
        XCTAssertEqual(result.issues.count, 2)
        XCTAssertEqual(result.issues[0].status, .inverted)
        XCTAssertEqual(result.issues[0].readerPhrase, "strongest win")

        let gaps = try LearningPromptParser.parseChapterGaps(
            evalJSON,
            rubric: rubric,
            highlightedQuotes: ["more offspring are born than can survive"],
            notes: [NoteEntry(id: "n1", quote: "heritable variation", body: "Key condition")]
        )
        XCTAssertEqual(gaps.count, 2)
        XCTAssertEqual(gaps[0].relatedNoteSnippet, "Key condition")
        XCTAssertTrue(gaps[1].wasHighlighted)
    }

    func testLearningAIRunnerRunsTwoSequentialBlindCallsWithHTTPFake() throws {
        let fakeHTTP = FakeAITransport()
        fakeHTTP.enqueueOpenAI(text: "{\"claims\":[{\"id\":\"c1\",\"claim\":\"Food grows slowly\",\"quote\":\"arithmetic\",\"trap\":\"confuse rates\"}],\"twist\":{\"prompt\":\"Change one thing: suppose food doubled.\",\"quote\":\"arithmetic\"}}")
        fakeHTTP.enqueueOpenAI(text: "{\"evaluations\":[{\"id\":\"c1\",\"status\":\"holds\",\"readerPhrase\":\"food is linear\",\"explanation\":\"Matches arithmetic growth.\"}]}")

        let router = AIRouter(
            settings: .default,
            openAIKey: "test-key",
            transport: fakeHTTP,
            runner: FakeCommandRunner()
        )
        let runner = LearningAIRunner(router: router)
        let book = BookText(title: "Malthus", pages: [BookPage(marker: "p. 1", section: "Ch 1", text: "Food increases in an arithmetic ratio.", page: 1)])
        let focus = Focus(quote: "Food increases in an arithmetic ratio.", page: 1, section: "Ch 1")
        let draft = "SENTINEL_READER_DRAFT food is linear"

        let result = try sync {
            try await runner.runHonestCheck(
                book: book,
                focus: focus,
                draft: draft,
                provider: .openai,
                cliDirectory: "/tmp/unused",
                originalBookPath: nil,
                fs: MemoryFileSystem(),
                now: 500
            )
        }
        XCTAssertEqual(fakeHTTP.recordedRequests.count, 2)
        let req1Body = String(decoding: fakeHTTP.recordedRequests[0].body, as: UTF8.self)
        let req2Body = String(decoding: fakeHTTP.recordedRequests[1].body, as: UTF8.self)
        XCTAssertFalse(req1Body.contains("SENTINEL_READER_DRAFT"))
        XCTAssertTrue(req2Body.contains("SENTINEL_READER_DRAFT"))
        XCTAssertEqual(result.holds.count, 1)
        XCTAssertEqual(result.issues.count, 0)
    }

    func testLearningAIRunnerPropagatesHTTPErrorAndUsesReadOnlyCLIFlags() throws {
        let failingHTTP = FakeAITransport()
        failingHTTP.enqueue(status: 503, body: "offline")
        let router = AIRouter(settings: .default, openAIKey: "k", transport: failingHTTP, runner: FakeCommandRunner())
        let runner = LearningAIRunner(router: router)
        let book = BookText(title: "Book", pages: [BookPage(marker: "p. 1", text: "Text", page: 1)])

        XCTAssertThrowsError(try sync {
            try await runner.runHonestCheck(
                book: book,
                focus: Focus(quote: "Text", page: 1),
                draft: "Draft",
                provider: .openai,
                cliDirectory: "/tmp/unused",
                originalBookPath: nil,
                fs: MemoryFileSystem(),
                now: 1
            )
        })

        let fakeCLI = FakeCommandRunner()
        fakeCLI.enqueueClaude(text: "{\"claims\":[{\"id\":\"c1\",\"claim\":\"Claim\",\"quote\":\"Text\"}],\"twist\":null}")
        fakeCLI.enqueueClaude(text: "{\"evaluations\":[{\"id\":\"c1\",\"status\":\"missing\",\"readerPhrase\":null,\"explanation\":\"Omitted.\"}]}")
        var cliSettings = AISettings.default
        cliSettings.claudeCLIPath = "/fake/claude"
        let cliRouter = AIRouter(settings: cliSettings, transport: FakeAITransport(), runner: fakeCLI)
        let cliRunner = LearningAIRunner(router: cliRouter)
        let cliResult = try sync {
            try await cliRunner.runHonestCheck(
                book: book,
                focus: Focus(quote: "Text", page: 1),
                draft: "Unrelated draft",
                provider: .claudeCLI,
                cliDirectory: "/tmp/cli-learn-test",
                originalBookPath: nil,
                fs: MemoryFileSystem(),
                now: 2
            )
        }
        XCTAssertEqual(fakeCLI.recordedInvocations.count, 2)
        for inv in fakeCLI.recordedInvocations {
            XCTAssertTrue(inv.arguments.contains("--permission-mode"))
            XCTAssertTrue(inv.arguments.contains("dontAsk"))
            XCTAssertTrue(inv.arguments.contains("Read,Grep,Glob"))
            XCTAssertFalse(inv.arguments.contains("--dangerously-skip-permissions"))
        }
        XCTAssertEqual(cliResult.issues.count, 1)
    }
}
