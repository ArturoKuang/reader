import Foundation
import XCTest
@testable import ReaderCore
@testable import ReaderModels
@testable import ReaderFormats
@testable import ReaderStorage
@testable import ReaderAI
@testable import ReaderTTS
@testable import ReaderUpdater

final class WordResolutionTests: XCTestCase {
    func testOutlineTitleIgnoresRowsWithoutAPage() {
        let outline = [
            OutlineRow(id: "a", title: "Intro", page: 1, depth: 0),
            OutlineRow(id: "b", title: "Part", page: nil, depth: 0),
            OutlineRow(id: "c", title: "Chapter 2", page: 5, depth: 1),
        ]
        XCTAssertEqual(outline.outlineTitle(atPage: 3), "Intro")
        XCTAssertEqual(outline.outlineTitle(atPage: 5), "Chapter 2")
        XCTAssertNil([OutlineRow(id: "b", title: "Part", page: nil, depth: 0)].outlineTitle(atPage: 1))
        XCTAssertNil(outline.outlineTitle(atPage: 0))
    }

    func testEffectiveDefinitionPrefersNonPlaceholderDefinition() {
        let withDef = WordEntry(id: "w_a", word: "alpha", definition: "  first letter  ", explanation: "fallback")
        XCTAssertEqual(WordStore.effectiveDefinition(for: withDef), "first letter")

        let placeholder = WordEntry(id: "w_b", word: "beta", definition: "No dictionary entry.", explanation: "  second letter ")
        XCTAssertEqual(WordStore.effectiveDefinition(for: placeholder), "second letter")

        let blank = WordEntry(id: "w_c", word: "gamma", definition: "   ", explanation: "third letter")
        XCTAssertEqual(WordStore.effectiveDefinition(for: blank), "third letter")

        let empty = WordEntry(id: "w_d", word: "delta", definition: "", explanation: nil)
        XCTAssertEqual(WordStore.effectiveDefinition(for: empty), "")
    }

    func testFromVaultPreservesOwnershipAndMetadata() {
        let entries = [
            VocabEntry(
                id: "w_1",
                word: "Axiom",
                chapter: 3,
                page: 42,
                meaning: "A self-evident truth.",
                bookContext: "Every proof starts from an axiom.",
                plainLanguage: "A starting rule.",
                added: "2026-01-01",
                readerOwned: true
            ),
            VocabEntry(
                id: "manual",
                word: "Lemma",
                chapter: nil,
                page: nil,
                meaning: "A helper theorem.",
                bookContext: "See the lemma below.",
                plainLanguage: nil,
                added: "2026-01-02",
                readerOwned: false
            ),
        ]

        let words = WordStore.fromVault(entries)
        XCTAssertEqual(words.count, 2)
        XCTAssertEqual(words[0].id, "w_1")
        XCTAssertEqual(words[0].definition, "A self-evident truth.")
        XCTAssertEqual(words[0].explanation, "A starting rule.")
        XCTAssertEqual(words[0].lookups.first?.section, "Chapter 3")
        XCTAssertEqual(words[0].lookups.first?.page, 42)

        XCTAssertEqual(words[1].id, "hand_lemma")
        XCTAssertNil(words[1].lookups.first?.section)
        XCTAssertNil(words[1].lookups.first?.page)
    }

    func testResolveWordPositionUsesStoredPageOrCFI() {
        let withPage = WordEntry(
            id: "w_p",
            word: "epistemic",
            definition: "",
            lookups: [LookupEntry(id: "l1", page: 12, section: "Chapter 1", quote: "epistemic", sentence: "An epistemic claim.", date: "")]
        )
        let pagePos = WordPositionResolver.resolve(withPage, bookText: nil, outline: [])
        XCTAssertEqual(pagePos, ReadingPosition(page: 12, cfi: nil, section: "Chapter 1", quote: "An epistemic claim."))

        let withCFI = WordEntry(
            id: "w_c",
            word: "fallibilism",
            definition: "",
            lookups: [LookupEntry(id: "l2", cfi: "epubcfi(/6/4!/4/2)", quote: "fallibilism", sentence: "", date: "")]
        )
        let cfiPos = WordPositionResolver.resolve(withCFI, bookText: nil, outline: [])
        XCTAssertEqual(cfiPos, ReadingPosition(page: nil, cfi: "epubcfi(/6/4!/4/2)", section: nil, quote: "fallibilism"))
    }

    func testResolveWordPositionPrefersTargetChapterAndWholeWordMatch() {
        let book = BookText(title: "Test", pages: [
            BookPage(marker: "p. 1", section: "Chapter 1", text: "The earth turns around the sun.", page: 1),
            BookPage(marker: "p. 2", section: "Chapter 1", text: "Art requires attention.", page: 2),
            BookPage(marker: "p. 3", section: "Chapter 2", text: "In chapter two, art is discussed again.", page: 3),
        ])

        let ch2Word = WordEntry(
            id: "w_art",
            word: "art",
            definition: "",
            lookups: [LookupEntry(id: "l1", section: "Chapter 2", quote: "art", sentence: "", date: "")]
        )
        let ch2Pos = WordPositionResolver.resolve(ch2Word, bookText: book, outline: [])
        XCTAssertEqual(ch2Pos?.page, 3)
        XCTAssertEqual(ch2Pos?.section, "Chapter 2")

        let noChapterWord = WordEntry(
            id: "w_art2",
            word: "art",
            definition: "",
            lookups: [LookupEntry(id: "l2", section: nil, quote: "art", sentence: "", date: "")]
        )
        let wholeWordPos = WordPositionResolver.resolve(noChapterWord, bookText: book, outline: [])
        XCTAssertEqual(wholeWordPos?.page, 2)
        XCTAssertEqual(wholeWordPos?.quote, "Art")
    }

    func testResolveWordPositionMatchesCollapsedWhitespaceAndFallsBackToOutline() {
        let book = BookText(title: "Test", pages: [
            BookPage(marker: "p. 1", section: "Chapter 1", text: "Good\n   explanations   are\nhard to vary.", page: 1),
        ])
        let wrapped = WordEntry(
            id: "w_w",
            word: "vary",
            definition: "",
            lookups: [LookupEntry(id: "l1", section: "Chapter 1", quote: "vary", sentence: "“Good explanations are hard to vary.”", date: "")]
        )
        let pos = WordPositionResolver.resolve(wrapped, bookText: book, outline: [])
        XCTAssertEqual(pos?.page, 1)

        let outline = [OutlineRow(id: "o1", title: "Chapter 4 — Creation", page: 88, depth: 0)]
        let outlineOnly = WordEntry(
            id: "w_o",
            word: "qualia",
            definition: "",
            lookups: [LookupEntry(id: "l2", section: "Chapter 4", quote: "qualia", sentence: "", date: "")]
        )
        let fallback = WordPositionResolver.resolve(outlineOnly, bookText: nil, outline: outline)
        XCTAssertEqual(fallback, ReadingPosition(page: 88, cfi: nil, section: "Chapter 4 — Creation", quote: "qualia"))
    }

    func testSectionByPageFillsRangesInOrder() {
        let outline = [
            OutlineRow(id: "o2", title: "Chapter 2", page: 4, depth: 0),
            OutlineRow(id: "o1", title: "Chapter 1", page: 2, depth: 0),
        ]
        XCTAssertEqual(
            WordPositionResolver.sectionByPage(outline: outline, count: 5),
            [nil, "Chapter 1", "Chapter 1", "Chapter 2", "Chapter 2"]
        )
    }

    func testAIErrorClassificationAndDisplayMessage() {
        XCTAssertTrue(AIErrorDiagnostic.missingKey(provider: .openai).needsSettings)
        XCTAssertTrue(AIErrorDiagnostic.missingCLI(provider: .claudeCLI).needsSettings)
        XCTAssertFalse(AIErrorDiagnostic.timeout(provider: .openai, seconds: 30).needsSettings)

        XCTAssertEqual(
            AIErrorDiagnostic.displayMessage(for: AIErrorDiagnostic.missingCLI(provider: .claudeCLI)),
            "Claude Code was not found."
        )
        XCTAssertEqual(
            AIErrorDiagnostic.displayMessage(for: ReaderFailure("custom failure")),
            "custom failure"
        )
    }
}
