import AppKit
import Foundation
import ReaderCore
import ReaderSync
import ReaderTestSupport
import XCTest
@testable import Reader

final class LearningIntegrationTests: XCTestCase {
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

    private func stageReview(_ kind: ReviewItemKind) throws -> (store: ReviewStore, path: String, card: FSRSCard) {
        let env = AppEnvironment.current
        let folder = try AppTestHarness.scratchRoot().appendingPathComponent(UUID().uuidString).path
        addTeardownBlock { try? FileManager.default.removeItem(atPath: folder) }
        let book = LibraryEntry(fingerprint: "review", pdfID: nil, epubID: nil, title: "Gravity",
                                bookPath: folder + "/Gravity.md", sidecarPath: folder + "/Gravity.reader",
                                placement: .sibling, updated: "")
        let front = FrontMatter(kind: "notes", document: "Gravity.md", fingerprint: book.fingerprint)
        var package = SidecarPackage.empty(identity: front)
        package.notes.notes = [
            NoteEntry(id: "n_fall", quote: "A stone", body: "Gravity pulls down."),
            NoteEntry(id: "n_next", quote: "A second stone", body: "Keep the next answer hidden.")
        ]
        package.words.words = [WordEntry(id: "w_summit", word: "summit", definition: "The highest point.")]
        try package.write(to: book.sidecarPath, fs: env.fs)
        let path = book.sidecarPath + "/learning.json"
        let card = FSRSCard.initial(id: kind == .word ? "w_summit" : "n_fall", itemKind: kind, now: 1_000_000)
        var state = LearningState.empty
        state.cards[card.id] = card
        try LearningStore.save(state, to: path, fs: env.fs)
        LibraryIndexRepository.shared.mutate { index, _ in index.documents = [book] }
        let store = ReviewStore()
        store.reload()
        XCTAssertEqual(store.currentEntry?.card, card)
        return (store, path, card)
    }

    private func addEarlierCard(to path: String) throws {
        let fs = AppEnvironment.current.fs
        var state = LearningStore.load(from: path, fs: fs)
        state.cards["n_next"] = .initial(id: "n_next", itemKind: .note, now: 0)
        try LearningStore.save(state, to: path, fs: fs)
    }

    func testReviewKeepsTheSameDraftWhenAnEarlierCardArrives() throws {
        let (store, path, card) = try stageReview(.note)
        let current = try XCTUnwrap(store.currentEntry)
        store.recallInput = "I remember the stone."
        store.confidence = .shaky
        try addEarlierCard(to: path)
        store.reload()
        XCTAssertEqual(store.dueItems.map(\.card.id), [card.id, "n_next"])
        XCTAssertEqual(store.recallInput, "I remember the stone.")
        XCTAssertEqual(store.confidence, .shaky)
        store.revealed = true
        store.grade(current, grade: .good)
        store.grade(current, grade: .easy)
        XCTAssertEqual(store.currentEntry?.card.id, "n_next")
        XCTAssertFalse(store.revealed)
        XCTAssertTrue(store.recallInput.isEmpty)
        let saved = LearningStore.load(from: path, fs: AppEnvironment.current.fs)
        XCTAssertEqual(saved.cards[card.id]?.lastGrade, .good)
        XCTAssertEqual(saved.cards[card.id]?.lastConfidence, .shaky)
        XCTAssertEqual(saved.cards["n_next"]?.turn, 0)
    }

    func testOverridingAWordNeverRevealsTheNextNote() throws {
        let (store, path, card) = try stageReview(.word)
        store.clozeInput = "peak"
        store.checkCloze()
        XCTAssertNotNil(store.recoveryCard)
        try addEarlierCard(to: path)
        store.overrideSameMeaning()
        XCTAssertEqual(store.currentEntry?.card, card)
        XCTAssertEqual(store.clozeInput, "peak")
        XCTAssertTrue(store.revealed)
        store.grade(try XCTUnwrap(store.currentEntry), grade: .good)
        XCTAssertEqual(store.currentEntry?.card.id, "n_next")
        XCTAssertFalse(store.revealed)
        XCTAssertEqual(LearningStore.load(from: path, fs: AppEnvironment.current.fs).cards[card.id]?.turn, 1)
    }

    func testReviewKeepsAnUnsaveableAnswerUntilRetry() throws {
        let (store, path, card) = try stageReview(.note)
        let fs = AppEnvironment.current.fs
        let original = try fs.read(path)
        let partial = Data("{".utf8)
        try fs.write(path, partial)
        let entry = try XCTUnwrap(store.currentEntry)
        store.recallInput = "What I remember"
        store.revealed = true
        store.grade(entry, grade: .good)
        XCTAssertEqual(try fs.read(path), partial)
        XCTAssertNil(store.receipt)
        XCTAssertNotNil(store.saveNotice)
        store.reload()
        XCTAssertEqual(store.currentEntry, entry)
        XCTAssertTrue(store.revealed)
        XCTAssertEqual(store.recallInput, "What I remember")
        try fs.write(path, original)
        store.grade(entry, grade: .good)
        XCTAssertNotNil(store.receipt)
        XCTAssertNil(store.saveNotice)
        XCTAssertEqual(LearningStore.load(from: path, fs: fs).cards[card.id]?.turn, 1)
    }

    func testAnEditedAnswerCannotReceiveThePreviousGrade() throws {
        let (store, path, card) = try stageReview(.note)
        let fs = AppEnvironment.current.fs
        let entry = try XCTUnwrap(store.currentEntry)
        store.recallInput = "It falls."
        store.confidence = .shaky
        store.revealed = true
        let notes = Paths.join(Paths.parent(path), "notes.md")
        let revised = try fs.readString(notes).replacingOccurrences(of: "Gravity pulls down.", with: "The stone falls sideways.")
        try fs.writeString(notes, revised)
        let before = try fs.read(path)
        store.grade(entry, grade: .good)
        XCTAssertEqual(try fs.read(path), before)
        XCTAssertEqual(try fs.readString(notes), revised)
        XCTAssertNil(store.receipt)
        XCTAssertNotNil(store.saveNotice)
        store.reload()
        XCTAssertEqual(store.recallInput, "It falls.")
        XCTAssertEqual(store.confidence, .shaky)
        store.refreshAfterFailure()
        XCTAssertEqual(store.currentEntry?.note?.body, "The stone falls sideways.")
        XCTAssertEqual(store.currentEntry?.card, card)
        XCTAssertTrue(store.recallInput.isEmpty)
        XCTAssertFalse(store.revealed)
        XCTAssertEqual(store.confidence, .none)
    }

    func testReviewRefreshKeepsTheAttemptSeparateFromAChangedQuestion() throws {
        let (store, path, _) = try stageReview(.note)
        let fs = AppEnvironment.current.fs
        let folder = Paths.parent(path)
        var package = try SidecarPackage.read(from: folder, fs: fs)
        package.notes.notes[0].extras["question"] = .string("Where did it land?")
        store.recallInput = "It falls."
        try package.write(to: folder, fs: fs)
        store.reload()
        XCTAssertNotNil(store.saveNotice)
        XCTAssertEqual(store.recallInput, "It falls.")
        store.refreshAfterFailure()
        XCTAssertEqual(store.currentEntry?.note?.extras["question"]?.string, "Where did it land?")
        XCTAssertTrue(store.recallInput.isEmpty)
        XCTAssertNil(store.saveNotice)
    }

    func testAChangedMeaningPreventsOverridingTheOldRecovery() throws {
        let (store, path, _) = try stageReview(.word)
        let fs = AppEnvironment.current.fs
        store.clozeInput = "peak"
        store.checkCloze()
        XCTAssertNotNil(store.recoveryCard)
        let before = try fs.read(path)
        let words = Paths.join(Paths.parent(path), "words.md")
        let edited = try fs.readString(words).replacingOccurrences(of: "The highest point.", with: "A meeting of leaders.")
        try fs.writeString(words, edited)
        store.overrideSameMeaning()
        XCTAssertNotNil(store.saveNotice)
        XCTAssertNil(store.receipt)
        XCTAssertEqual(store.recoveryWrongTyped, "peak")
        XCTAssertEqual(try fs.read(path), before)
        XCTAssertEqual(try fs.readString(words), edited)
    }

    func testGradingTheRevisedNoteDoesNotBringBackAnOldCopyOnSave() throws {
        try exerciseOpenNoteEdit(pending: false)
    }

    func testAnEditOnReturnFromRecoveryKeepsTheAnswerWithItsQuestion() throws {
        let (store, path, _) = try stageReview(.note)
        let fs = AppEnvironment.current.fs
        store.recallInput = "Almost remembered"
        store.revealed = true
        store.grade(try XCTUnwrap(store.currentEntry), grade: .forgot)
        let schedule = try fs.read(path)
        let notes = Paths.join(Paths.parent(path), "notes.md")
        let revised = try fs.readString(notes).replacingOccurrences(of: "Gravity pulls down.", with: "Revised note")
        try fs.writeString(notes, revised)
        store.reload()
        XCTAssertTrue(store.needsNewAnswer)
        XCTAssertEqual(store.answerDraft, "Almost remembered")
        store.deferRecoveryToTomorrow()
        XCTAssertEqual(try fs.read(path), schedule)
        store.refreshAfterFailure()
        XCTAssertNil(store.recoveryEntry)
        XCTAssertTrue(store.answerDraft.isEmpty)
        XCTAssertEqual(store.currentEntry?.note?.body, "Revised note")
    }

    func testAPendingNoteEditCannotReceiveAGradeForTheOldAnswer() throws {
        try exerciseOpenNoteEdit(pending: true)
    }

    private func exerciseOpenNoteEdit(pending: Bool) throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.books(format: .markdown, tier: .small, platform: .mac, opens: true).first)
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "review-edited-\(pending)")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }
        let (doc, _) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        let session = try XCTUnwrap(doc.session)
        let fs = AppEnvironment.current.fs
        let id = "n_before_edit"
        session.package.notes.notes.append(NoteEntry(id: id, quote: "Falls", body: "Original answer"))
        session.learning.addToReview(noteID: id)
        let enrolled = try XCTUnwrap(session.learning.reviewCard(id: id))
        var due = enrolled
        due.dueAt = 1
        try session.learning.applyReviewedCard(due, replacing: enrolled)
        try session.saveNow()

        let store = ReviewStore()
        store.reload()
        let first = try XCTUnwrap(store.currentEntry)
        XCTAssertEqual(first.card.id, id)
        store.recallInput = "My first answer"
        store.revealed = true
        if pending {
            let token = try XCTUnwrap(session.beginNoteEdit(id: id))
            session.queueNoteBody(token, body: "Revised answer")
        } else {
            let file = Paths.join(session.directory, "notes.md")
            let update = try fs.readString(file).replacingOccurrences(of: "Original answer", with: "Revised answer")
            try fs.writeString(file, update)
        }
        store.grade(first, grade: .easy)
        XCTAssertNil(store.receipt)
        XCTAssertEqual(store.recallInput, "My first answer")
        XCTAssertEqual(session.learning.reviewCard(id: id), due)
        if pending { try session.saveNow() }
        store.refreshAfterFailure()
        let fresh = try XCTUnwrap(store.currentEntry)
        XCTAssertEqual(fresh.note?.body, "Revised answer")
        XCTAssertTrue(store.recallInput.isEmpty)
        store.revealed = true
        store.grade(fresh, grade: .good)
        XCTAssertNotNil(store.receipt)
        try session.saveNow()
        let saved = try SidecarPackage.read(from: session.directory, fs: fs)
        XCTAssertFalse(saved.notes.notes.contains { $0.body == "Original answer" })
        let target = try XCTUnwrap(saved.notes.notes.first { $0.id == id })
        XCTAssertEqual(target.body, "Revised answer")
        let mirror = try XCTUnwrap(FSRSCard.fromJSONValue(try XCTUnwrap(target.extras["fsrs"]), id: id, itemKind: .note))
        XCTAssertTrue(mirror.matchesReview(try XCTUnwrap(session.learning.reviewCard(id: id))))
        XCTAssertEqual(mirror.lastGrade, .good)
        try staged.hashGuard.verify()
    }

    func testReviewKeepsThePromptWhenAnAlternativeArrivesDuringRecall() throws {
        let env = AppEnvironment.current
        let fake = try XCTUnwrap(env.fakeHTTPTransport)
        _ = try env.secrets.update(account: "openai", secret: "fake-openai-key")
        var settings = env.settings.load()
        settings.defaultProvider = .openai
        env.settings.save(settings)
        let note = NoteEntry(id: "n_review", quote: "The Moon is falling.", body: "It keeps missing the Earth.")
        let store = ReviewStore()
        store.dueItems = [DueReviewEntry(
            bookFingerprint: "sample", bookTitle: "Gravity", bookPath: "", sidecarPath: "",
            vaultBookFolder: nil, card: .initial(id: note.id, itemKind: .note, now: 0), note: note
        )]
        fake.reset()
        fake.enqueueOpenAI(text: #"{"prompt":"What would happen in a vacuum?"}"#)
        store.requestAnotherSetting()
        XCTAssertTrue(store.scenarioLoading)
        // Start writing before the reply can be applied on the main thread.
        store.recallInput = "Sideways motion matters."
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { !store.scenarioLoading })
        XCTAssertNil(store.dynamicScenario)
        XCTAssertNil(store.scenarioPausedMessage)
        XCTAssertEqual(store.recallInput, "Sideways motion matters.")
        XCTAssertEqual(fake.recordedRequests.count, 1)

        store.recallInput = ""
        fake.enqueueOpenAI(text: #"{"prompt":"What would happen on Mars?"}"#)
        store.requestAnotherSetting()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { !store.scenarioLoading })
        XCTAssertEqual(store.dynamicScenario?.prompt, "What would happen on Mars?")

        fake.enqueue(status: 503, body: "offline")
        store.requestAnotherSetting()
        store.confidence = .shaky
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 5) { !store.scenarioLoading })
        XCTAssertNil(store.scenarioPausedMessage)
        XCTAssertFalse(store.lockedLocal)
        XCTAssertEqual(store.dynamicScenario?.prompt, "What would happen on Mars?")
    }

    func testRecheckingAChapterKeepsNewerTypingAndTheOpenConnection() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.books(format: .pdf, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first)
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "chapter-recheck")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }
        let env = AppEnvironment.current
        let fake = try XCTUnwrap(env.fakeHTTPTransport)
        _ = try env.secrets.update(account: "openai", secret: "fake-openai-key")
        var settings = env.settings.load()
        settings.defaultProvider = .openai
        env.settings.save(settings)
        let (doc, _) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        let session = try XCTUnwrap(doc.session)
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { session.bookText != nil })
        let learning = session.learning
        learning.startChapterWrap()
        learning.updateWrapRecall("A fox jumps.")
        learning.wrapStep = .localCompare
        fake.reset()
        fake.enqueueOpenAI(text: #"{"claims":[{"id":"fox","claim":"The fox is brown.","quote":"brown fox","trap":""}]}"#)
        fake.enqueueOpenAI(text: #"{"evaluations":[{"id":"fox","status":"missing","explanation":"The colour is missing."}]}"#)
        learning.runChapterGapCheck()
        XCTAssertTrue(learning.wrapPhase.isBusy)
        learning.updateWrapRecall("A brown fox jumps.")
        learning.wrapStep = .connect
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) { learning.wrapPhase == .done })
        XCTAssertEqual(learning.wrapStep, .connect)
        XCTAssertEqual(learning.wrapLastCheckedDraft, "A fox jumps.")
        let path = try XCTUnwrap(learning.statePath)
        let record = try XCTUnwrap(LearningStore.load(from: path, fs: env.fs).chapterWraps[learning.wrapChapterKey])
        XCTAssertEqual(record.lastCheckedDraft, "A fox jumps.")
        XCTAssertEqual(record.recallDraft, "A brown fox jumps.")
        XCTAssertEqual(fake.recordedRequests.count, 2)
        try staged.hashGuard.verify()
    }

    func testChapterConnectionKeepsDraftsAndLinksWithTheirPair() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.books(format: .pdf, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first)
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "chapter-connection")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }
        let (doc, _) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        let session = try XCTUnwrap(doc.session)
        let learning = session.learning
        let path = try XCTUnwrap(learning.statePath)
        let local = ["a", "b", "c"].map { NoteEntry(id: "n_\($0)", quote: "Quote \($0)", body: "Idea \($0)") }
        session.package.notes.notes = [local[0]]
        learning.startChapterWrap()
        learning.wrapSynthesisDraft = "Only one note."
        learning.saveSynthesisConnection()
        XCTAssertNil(learning.wrapSavedSynthesisID)
        XCTAssertTrue(learning.state.synthesisLinks.isEmpty)

        session.package.notes.notes = local
        learning.startChapterWrap()
        let firstPair = "\(session.fingerprint):n_b"
        let nextPair = "\(session.fingerprint):n_c"
        learning.wrapSelectedChapterNoteID = "n_a"
        learning.wrapSelectedOtherNoteID = firstPair
        learning.wrapSynthesisDraft = "A relates to B."
        learning.wrapSelectedOtherNoteID = nextPair
        XCTAssertEqual(learning.wrapSynthesisDraft, "")
        learning.wrapSynthesisDraft = "A challenges C."
        let drafts = LearningStore.load(from: path, fs: AppEnvironment.current.fs).drafts
        XCTAssertEqual(Set(drafts.values.filter { $0.kind == .synthesis }.map(\.body)), ["A relates to B.", "A challenges C."])
        learning.loadState()
        learning.wrapSelectedOtherNoteID = firstPair
        XCTAssertEqual(learning.wrapSynthesisDraft, "A relates to B.")
        learning.wrapSelectedOtherNoteID = nextPair
        learning.saveSynthesisConnection()
        let saved = try XCTUnwrap(session.notes.first { $0.id == learning.wrapSavedSynthesisID })
        XCTAssertEqual(saved.body, "A challenges C.")
        XCTAssertEqual(saved.extras["links"], .array([.string("n_a"), .string("n_c")]))
        let disk = LearningStore.load(from: path, fs: AppEnvironment.current.fs)
        XCTAssertEqual(disk.synthesisLinks[saved.id]?.map(\.noteID), ["n_a", "n_c"])
        XCTAssertEqual(disk.synthesisLinks["n_c"]?.map(\.noteID), [saved.id])
        XCTAssertNil(disk.synthesisLinks["n_b"])
        XCTAssertEqual(disk.drafts.values.map(\.body), ["A relates to B."])

        // Re-entering Study in the same window must also find the unfinished
        // pair. A saved confirmation for A+C should not hide the draft for A+B.
        learning.startChapterWrap()
        XCTAssertNil(learning.wrapSavedSynthesisID)
        XCTAssertEqual(learning.chapterPair?.second.id, firstPair)
        XCTAssertEqual(learning.wrapSynthesisDraft, "A relates to B.")
        XCTAssertEqual(learning.state.chapterWraps[learning.wrapChapterKey]?.synthesisNoteID, saved.id)

        let other = CrossBookNote(
            bookFingerprint: "another", bookTitle: "Another book", bookPath: "/another",
            sidecarPath: "/another.reader", vaultBookFolder: nil,
            note: NoteEntry(id: "n_d", quote: "From elsewhere", body: "A different angle")
        )
        learning.crossBookNotes = [other]
        learning.wrapSelectedOtherNoteID = other.id
        XCTAssertEqual(learning.wrapSynthesisDraft, "")
        learning.wrapSynthesisDraft = "Across books."
        learning.saveSynthesisConnection()
        let linked = try XCTUnwrap(learning.wrapSavedSynthesisID)
        XCTAssertEqual(learning.state.synthesisLinks[linked]?.map(\.bookFingerprint), [session.fingerprint, "another"])
        XCTAssertNil(learning.state.synthesisLinks["n_d"])
        try session.saveNow()
        try staged.hashGuard.verify()
    }

    func testHonestCheckBlindRubricOwnWordsAndOfflineDraftPreservation() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.books(format: .pdf, tier: .small, tags: ["text-layer"], platform: .mac, opens: true).first)
        let quote = try XCTUnwrap(book.expect.quotes?.first)
        let staged = try AppTestHarness.stageBook(book, mode: .sidecar, paths: paths, caseName: "learning-honest-check")
        let originalSHA = SHA256.hex(try Data(contentsOf: staged.bookFileURL))
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        let env = AppEnvironment.current
        let fakeHTTP = try XCTUnwrap(env.fakeHTTPTransport)
        _ = try env.secrets.update(account: "openai", secret: "fake-openai-key")
        var settings = env.settings.load()
        settings.defaultProvider = .openai
        settings.openAIModel = "gpt-4o-mini"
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

        // 1. Two-stage blind rubric check
        fakeHTTP.reset()
        fakeHTTP.enqueueOpenAI(text: """
        {"claims":[{"id":"c1","claim":"Key point from the passage","quote":"\(quote.quote.prefix(20))","trap":"Overstatement"}],"twist":{"prompt":"Change one thing: reverse the premise.","quote":"\(quote.quote.prefix(20))"}}
        """)
        fakeHTTP.enqueueOpenAI(text: """
        {"evaluations":[{"id":"c1","status":"inverted","readerPhrase":"DRAFT_SENTINEL_FLAWED","explanation":"Turns the premise around."}]}
        """)
        session.learning.openHonestCheck(focus: selection)
        session.learning.honestCheckDraft = "DRAFT_SENTINEL_FLAWED paraphrase in my own words"
        session.learning.runHonestCheck()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) {
            if case .done = session.learning.honestCheckPhase { return true }
            return false
        }, "Honest check timed out")
        XCTAssertEqual(fakeHTTP.recordedRequests.count, 2)
        let req1 = String(decoding: fakeHTTP.recordedRequests[0].body, as: UTF8.self)
        let req2 = String(decoding: fakeHTTP.recordedRequests[1].body, as: UTF8.self)
        XCTAssertFalse(req1.contains("DRAFT_SENTINEL_FLAWED"))
        XCTAssertTrue(req2.contains("DRAFT_SENTINEL_FLAWED"))

        // 2. Keep saves only the reader's own words (ai == false)
        session.learning.keepHonestCheckDraft()
        try session.saveNow()
        let savedNote = try XCTUnwrap(session.notes.first)
        XCTAssertEqual(savedNote.body, "DRAFT_SENTINEL_FLAWED paraphrase in my own words")
        XCTAssertFalse(savedNote.ai)
        XCTAssertTrue(session.learning.unfinishedPassageDrafts.isEmpty)

        // 3. Offline failure pauses cleanly and keeps draft in learning.json
        fakeHTTP.reset()
        fakeHTTP.enqueue(status: 503, body: "offline")
        session.learning.openHonestCheck(focus: selection, noteID: nil, initialDraft: "Offline partial thought")
        session.learning.runHonestCheck()
        XCTAssertTrue(AppTestHarness.waitUntil(timeout: 10) {
            if case .pausedOffline = session.learning.honestCheckPhase { return true }
            return false
        })
        XCTAssertTrue(session.learning.localCompareOpen)
        XCTAssertEqual(session.learning.unfinishedPassageDrafts.count, 1)
        let learningPath = try XCTUnwrap(session.learning.statePath)
        let diskState = LearningStore.load(from: learningPath, fs: env.fs)
        XCTAssertEqual(diskState.drafts.count, 1)

        // 4. Re-entry cue + traveling guess
        session.learning.state.reentry.lastClosedAt = Date().timeIntervalSince1970 - 4 * FSRSScheduler.daySeconds
        session.learning.showReentryCue(force: false)
        XCTAssertTrue(session.learning.reentryVisible)
        XCTAssertNotNil(session.learning.reentryNote)
        session.learning.reentryGuessDraft = "My pre-read guess"
        session.learning.commitTravelingGuess()
        XCTAssertNotNil(LearningStore.load(from: learningPath, fs: env.fs).reentry.travelingGuess)

        // 5. Chapter wrap recall + 2-note synthesis
        let secondSelection = SelectionContext(
            text: "A second distinct passage for synthesis.",
            page: (quote.page ?? 1) + 1,
            cfi: nil,
            section: "Chapter 2",
            prefix: "",
            suffix: "",
            sentence: "A second distinct passage for synthesis.",
            rects: [],
            ttsStart: nil
        )
        session.addNote(to: secondSelection, body: "Second note in this book", ai: false, provider: nil)
        session.learning.startChapterWrap()
        session.learning.updateWrapRecall("What I remember from this chapter.")
        session.learning.saveChapterRecall()
        XCTAssertTrue(session.notes.contains { $0.scope == "chapter" && !$0.ai })
        session.learning.wrapSynthesisDraft = "Both notes point to the same constraint."
        session.learning.saveSynthesisConnection()
        XCTAssertTrue(session.notes.contains { $0.scope == "synthesis" && $0.extras["learningKind"]?.string == "synthesis" })

        // 6. Explicit FSRS-6 opt-in + ReviewStore grading + false-lapse override
        let noteID = savedNote.id
        session.learning.addToReview(noteID: noteID)
        XCTAssertTrue(session.learning.isInReview(id: noteID))
        let enrolled = try XCTUnwrap(session.learning.reviewCard(id: noteID))
        var card = enrolled
        card.dueAt = Date().timeIntervalSince1970 - 3600
        card.lastReviewedAt = Date().timeIntervalSince1970 - 4 * FSRSScheduler.daySeconds
        try session.learning.applyReviewedCard(card, replacing: enrolled)
        try session.saveNow()

        let store = ReviewStore()
        store.reload()
        let dueItem = try XCTUnwrap(store.dueItems.first(where: { $0.card.id == noteID }))
        XCTAssertEqual(store.currentEntry?.id, dueItem.id)
        XCTAssertTrue(dueItem.card.matchesReview(card))
        store.grade(dueItem, grade: .forgot, wrongTyped: "near miss")
        XCTAssertNil(store.saveNotice)
        XCTAssertNotNil(store.recoveryCard)
        store.overrideSameMeaning()
        XCTAssertNil(store.recoveryCard)
        let restored = try XCTUnwrap(session.learning.reviewCard(id: noteID))
        XCTAssertEqual(restored.turn, 0)
        store.reload()
        let retryItem = try XCTUnwrap(store.dueItems.first(where: { $0.card.id == noteID }))
        store.grade(retryItem, grade: .good)
        let graded = try XCTUnwrap(session.learning.reviewCard(id: noteID))
        XCTAssertEqual(graded.turn, 1)
        XCTAssertEqual(graded.lastGrade, .good)

        try session.saveNow()
        let notesText = try String(contentsOfFile: Paths.join(session.directory, "notes.md"), encoding: .utf8)
        XCTAssertTrue(notesText.contains("DRAFT_SENTINEL_FLAWED"))
        XCTAssertTrue(notesText.contains("fsrs"))

        let afterSHA = SHA256.hex(try Data(contentsOf: staged.bookFileURL))
        XCTAssertEqual(afterSHA, originalSHA, "Reader must never modify book bytes")
        AppTestHarness.closeDocument(doc, windowController: wc)
    }

    func testVaultModeStoresLearningFileInBookFolder() throws {
        let (manifest, paths) = try AppTestHarness.loadManifest()
        let book = try XCTUnwrap(manifest.books(format: .markdown, tier: .small, platform: .mac, opens: true).first)
        let staged = try AppTestHarness.stageBook(book, mode: .vault, paths: paths, caseName: "learning-vault")
        defer {
            AppTestHarness.closeAllOpenDocuments()
            staged.cleanup()
        }

        let (doc, wc) = try AppTestHarness.openDocument(at: staged.openURL, timeout: 20)
        let session = try XCTUnwrap(doc.session)
        XCTAssertTrue(session.usesVault)
        let path = try XCTUnwrap(session.learning.statePath)
        XCTAssertTrue(path.hasSuffix(".reader-learning.json"), "Unexpected vault learning path: \(path)")
        session.learning.state.reentry.recallDraft = "Vault recall draft"
        session.learning.saveState()
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        XCTAssertEqual(LearningStore.load(from: path, fs: AppEnvironment.current.fs).reentry.recallDraft, "Vault recall draft")
        AppTestHarness.closeDocument(doc, windowController: wc)
    }
}
