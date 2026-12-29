import Foundation
import ReaderCore
import XCTest

final class LearningModelsTests: XCTestCase {
    private let baseTime: TimeInterval = 1_760_000_000

    func testLearningStoreFilePathAndRoundTrip() throws {
        let fs = MemoryFileSystem()
        let sidecarDir = "/books/Darwin.reader"
        let vaultDir = "/vault/Darwin"
        try fs.createDirectory(sidecarDir)
        try fs.createDirectory(vaultDir)

        XCTAssertEqual(
            LearningStore.filePath(directory: sidecarDir, usesVault: false, bookFolder: nil),
            "/books/Darwin.reader/learning.json"
        )
        XCTAssertEqual(
            LearningStore.filePath(directory: sidecarDir, usesVault: true, bookFolder: vaultDir),
            "/vault/Darwin/.reader-learning.json"
        )

        var state = LearningState.empty
        state.reentry.lastClosedAt = baseTime - 4 * FSRSScheduler.daySeconds
        state.reentry.travelingGuess = TravelingGuess(
            id: "g1",
            question: "What limits population growth?",
            guess: "Food supply rises slower than population.",
            page: 3,
            section: "Chapter 3",
            createdAt: baseTime
        )
        state.cards["n1"] = FSRSCard.initial(id: "n1", itemKind: .note, now: baseTime)
        state.drafts["passage:1"] = UnfinishedDraft(
            id: "passage:1",
            kind: .passage,
            quote: "Struggle for existence",
            body: "My partial draft",
            page: 2,
            prefix: "One chapter on",
            suffix: "is still to come.",
            updatedAt: baseTime
        )
        let path = LearningStore.filePath(directory: sidecarDir, usesVault: false, bookFolder: nil)
        try LearningStore.save(state, to: path, fs: fs)
        let reloaded = LearningStore.load(from: path, fs: fs)
        XCTAssertEqual(reloaded, state)
    }

    func testPassageDraftFromBeforeSelectionContextStillDecodes() throws {
        let json = #"{"id":"p","kind":"passage","quote":"these words","question":"","body":"My draft","page":3,"updatedAt":1}"#
        let draft = try JSONDecoder().decode(UnfinishedDraft.self, from: Data(json.utf8))
        XCTAssertEqual(draft.body, "My draft")
        XCTAssertNil(draft.prefix)
        XCTAssertNil(draft.suffix)
    }

    func testReconcileMergesNewerExtrasAndPrunesDeletedItems() {
        var state = LearningState.empty
        let older = FSRSCard.initial(id: "n1", itemKind: .note, now: baseTime)
        let newer = FSRSScheduler.schedule(older, grade: .good, now: baseTime + 4 * FSRSScheduler.daySeconds)
        state.cards["n1"] = older
        state.cards["deleted_note"] = FSRSCard.initial(id: "deleted_note", itemKind: .note, now: baseTime)

        var note = NoteEntry(id: "n1", quote: "Q", body: "My note")
        note.extras["fsrs"] = newer.toJSONValue()
        let wordCard = FSRSCard.initial(id: "w_drift", itemKind: .word, now: baseTime)
        var word = WordEntry(id: "w_drift", word: "drift", definition: "slow shift")
        word.extras["fsrs"] = wordCard.toJSONValue()

        LearningStore.reconcile(&state, notes: [note], words: [word])
        XCTAssertEqual(state.cards["n1"], newer)
        XCTAssertEqual(state.cards["w_drift"], wordCard)
        XCTAssertNil(state.cards["deleted_note"])

        let identity = FrontMatter(kind: "notes", document: "book.pdf", fingerprint: "sha256:abc")
        var pkg = SidecarPackage.empty(identity: identity)
        pkg.notes.notes = [NoteEntry(id: "n1", quote: "Q", body: "My note")]
        pkg.words.words = [WordEntry(id: "w_drift", word: "drift", definition: "slow shift")]
        let changed = LearningStore.applyExtras(from: state, to: &pkg)
        XCTAssertTrue(changed)
        XCTAssertEqual(pkg.notes.notes[0].extras["fsrs"], newer.toJSONValue())
        XCTAssertEqual(pkg.words.words[0].extras["fsrs"], wordCard.toJSONValue())
        XCTAssertFalse(LearningStore.applyExtras(from: state, to: &pkg))
    }

    func testReentryShouldOfferLogic() {
        var reentry = ReentryState(lastClosedAt: baseTime - 4 * FSRSScheduler.daySeconds)
        XCTAssertEqual(reentry.daysAway(now: baseTime), 4)
        XCTAssertTrue(reentry.shouldOfferReentry(now: baseTime, hasNotes: true))
        XCTAssertFalse(reentry.shouldOfferReentry(now: baseTime, hasNotes: false))

        reentry.lastDismissedAt = baseTime - FSRSScheduler.daySeconds
        XCTAssertFalse(reentry.shouldOfferReentry(now: baseTime, hasNotes: true))
    }

    func testWordReviewUsesTheSentenceThatSuppliedTheBlankAndHidesEveryOccurrence() {
        let unrelated = LookupEntry(id: "l_other", page: 2, quote: "toss", sentence: "He tossed a ball.", date: "")
        let line = LookupEntry(id: "l_2", page: 3, quote: "Throw", sentence: "Throw it, then throw it farther.", date: "")
        var word = WordEntry(id: "w_throw", word: "throw", definition: "A throw sends a ball through the air.",
                             lookups: [unrelated, line])
        let cue = WordReviewCue(word)
        XCTAssertEqual(cue.lookup?.page, 3)
        XCTAssertEqual(cue.prompt, "________ it, then ________ it farther.")
        XCTAssertEqual(cue.hint, "A ________ sends a ball through the air.")
        XCTAssertEqual(cue.answer, line.sentence)
        XCTAssertEqual(cue.meaning, word.definition)
        let partial = LookupEntry(id: "l_part", page: 1, quote: "throwing", sentence: "Try throwing it.", date: "")
        word.lookups = [partial, unrelated, line]
        XCTAssertEqual(WordReviewCue(word), cue)
        word.lookups = [unrelated]
        let fallback = WordReviewCue(word)
        XCTAssertNil(fallback.prompt)
        XCTAssertNil(fallback.lookup)
        XCTAssertEqual(fallback.answer, "throw")
        XCTAssertTrue(fallback.canRecall)
    }

    func testWordReviewHandlesMissingContextAndUsesASavedExplanation() {
        let line = LookupEntry(id: "l_1", quote: "throw", sentence: "Throw.", date: "")
        var word = WordEntry(id: "w_throw", word: "throw", definition: "No dictionary entry.",
                             explanation: "Send a ball through the air.", lookups: [line])
        let cue = WordReviewCue(word)
        XCTAssertNil(cue.prompt)
        XCTAssertEqual(cue.hint, word.explanation)
        XCTAssertEqual(cue.answer, word.word)
        XCTAssertEqual(cue.lookup?.id, line.id)
        word.explanation = nil
        XCTAssertFalse(WordReviewCue(word).canRecall)
        word.definition = "Throw!"
        XCTAssertFalse(WordReviewCue(word).canRecall)
        word.lookups[0].sentence = "Throw the ball."
        XCTAssertTrue(WordReviewCue(word).canRecall)
    }

    func testClozePromptPreservesSpellingAndMasksRepeatedWholeWords() {
        XCTAssertEqual(LearningTextAnalyzer.clozePrompt(word: "art", text: "Part of the Art of art."), "Part of the ________ of ________.")
        XCTAssertEqual(LearningTextAnalyzer.clozePrompt(word: "a+b", text: "a+b, A+B."), "________, ________.")
        XCTAssertEqual(LearningTextAnalyzer.clozePrompt(word: "çay", text: "İstanbul’da ÇAY."), "İstanbul’da ________.")
        XCTAssertEqual(LearningTextAnalyzer.clozePrompt(word: "読書", text: "今日は読書日和だ"), "今日は________日和だ")
        XCTAssertNil(LearningTextAnalyzer.clozePrompt(word: "", text: "a word"))
        XCTAssertNil(LearningTextAnalyzer.clozePrompt(word: "else", text: "a word"))
    }

    func testTextAnalyzerHelpers() {
        let clauses = LearningTextAnalyzer.passageClauses(
            from: "Variation arises independently of need. Selection filters which variants survive; drift shifts small populations."
        )
        XCTAssertEqual(clauses.count, 3)

        let cloze = LearningTextAnalyzer.clozeSentence(
            word: "scarcity",
            sentence: "Geometric growth meets arithmetic scarcity in every habitat."
        )
        XCTAssertEqual(cloze?.before, "Geometric growth meets arithmetic ")
        XCTAssertEqual(cloze?.match, "scarcity")
        XCTAssertEqual(cloze?.after, " in every habitat.")

        XCTAssertTrue(LearningTextAnalyzer.clozeMatches(typed: "Scarcity.", expected: "scarcity"))
        XCTAssertTrue(LearningTextAnalyzer.clozeMatches(typed: "adapted", expected: "adapt"))
        XCTAssertFalse(LearningTextAnalyzer.clozeMatches(typed: "abundance", expected: "scarcity"))

        let hl1 = HighlightEntry(id: "h1", color: 1, page: 1, quote: "Variation arises independently before selection operates")
        let hl2 = HighlightEntry(id: "h2", color: 2, page: 2, quote: "Domestic pigeons diverge rapidly under selective breeding")
        let omitted = LearningTextAnalyzer.omittedHighlights(
            recall: "Variation arises before selection filters traits.",
            highlights: [hl1, hl2]
        )
        XCTAssertEqual(omitted.map(\.id), ["h2"])

        let c1 = CrossBookNote(
            bookFingerprint: "sha256:1",
            bookTitle: "Malthus",
            bookPath: "/books/malthus.pdf",
            sidecarPath: "/books/malthus.reader",
            vaultBookFolder: nil,
            note: NoteEntry(id: "m1", quote: "food grows arithmetically", body: "Population outstrips food scarcity.")
        )
        let c2 = CrossBookNote(
            bookFingerprint: "sha256:2",
            bookTitle: "Notes",
            bookPath: "/books/notes.md",
            sidecarPath: "/books/notes.reader",
            vaultBookFolder: nil,
            note: NoteEntry(id: "g1", quote: "weather patterns", body: "Rain falls in autumn.")
        )
        let ranked = LearningTextAnalyzer.overlappingNotes(
            currentText: "Population growth hits food scarcity.",
            candidates: [c2, c1],
            limit: 1
        )
        XCTAssertEqual(ranked.map(\.bookTitle), ["Malthus"])
    }

    func testLibraryLearningIndexLoadsCrossBookDueItemsAndSavesUpdates() throws {
        let fs = MemoryFileSystem()
        let sidecarA = "/books/A.reader"
        let sidecarB = "/books/B.reader"
        try fs.createDirectory(sidecarA)
        try fs.createDirectory(sidecarB)

        let idA = FrontMatter(kind: "notes", document: "A.pdf", fingerprint: "sha256:a")
        var pkgA = SidecarPackage.empty(identity: idA)
        pkgA.notes.notes = [NoteEntry(id: "nA", page: 2, quote: "Quote A", body: "Note about selection")]
        try pkgA.write(to: sidecarA, fs: fs)

        let idB = FrontMatter(kind: "notes", document: "B.pdf", fingerprint: "sha256:b")
        var pkgB = SidecarPackage.empty(identity: idB)
        pkgB.words.words = [WordEntry(id: "w_check", word: "check", definition: "restraint")]
        try pkgB.write(to: sidecarB, fs: fs)

        var stateA = LearningState.empty
        stateA.cards["nA"] = FSRSCard.initial(id: "nA", itemKind: .note, now: baseTime - 4 * FSRSScheduler.daySeconds)
        try LearningStore.save(stateA, to: Paths.join(sidecarA, "learning.json"), fs: fs)

        var stateB = LearningState.empty
        stateB.cards["w_check"] = FSRSCard.initial(id: "w_check", itemKind: .word, now: baseTime - 5 * FSRSScheduler.daySeconds)
        try LearningStore.save(stateB, to: Paths.join(sidecarB, "learning.json"), fs: fs)

        let entryA = LibraryEntry(fingerprint: "sha256:a", pdfID: nil, epubID: nil, title: "A", bookPath: "/books/A.pdf", sidecarPath: sidecarA, placement: .sibling, updated: "")
        let entryB = LibraryEntry(fingerprint: "sha256:b", pdfID: nil, epubID: nil, title: "B", bookPath: "/books/B.pdf", sidecarPath: sidecarB, placement: .sibling, updated: "")
        let index = LibraryIndex(documents: [entryA, entryB])

        let due = LibraryLearningIndex.loadAllDueItems(index: index, now: baseTime, fs: fs)
        XCTAssertEqual(due.count, 2)
        XCTAssertEqual(due[0].bookTitle, "B")
        XCTAssertTrue(due[0].isWord)
        XCTAssertEqual(due[1].bookTitle, "A")

        let cross = LibraryLearningIndex.loadCrossBookNotes(excludingFingerprint: "sha256:b", index: index, fs: fs)
        XCTAssertEqual(cross.count, 1)
        XCTAssertEqual(cross[0].note.id, "nA")

        let graded = FSRSScheduler.schedule(due[1].card, grade: .good, now: baseTime)
        try LibraryLearningIndex.saveCardUpdate(graded, bookEntry: entryA, fs: fs)
        let savedPkgA = try SidecarPackage.read(from: sidecarA, fs: fs)
        XCTAssertEqual(savedPkgA.notes.notes[0].extras["fsrs"], graded.toJSONValue())
        XCTAssertEqual(LibraryLearningIndex.loadAllDueItems(index: index, now: baseTime, fs: fs).count, 1)
    }
}
