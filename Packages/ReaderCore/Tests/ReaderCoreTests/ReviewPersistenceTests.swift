import Foundation
import ReaderCore
import XCTest

final class ReviewPersistenceTests: XCTestCase {
    private let book = LibraryEntry(
        fingerprint: "sha256:test", pdfID: nil, epubID: nil, title: "Gravity",
        bookPath: "/Gravity.md", sidecarPath: "/Gravity.reader", placement: .sibling, updated: ""
    )
    private let path = "/Gravity.reader/learning.json"
    private let now = 1_760_000_000.0

    func testReviewIdentitySurvivesThePrecisionOfSavedComments() throws {
        for offset in 0..<100 {
            let card = FSRSCard.initial(id: "w_stone", itemKind: .word, now: now + Double(offset) / 1000)
            let json = try XCTUnwrap(ReaderComment.parse(line: ReaderComment.render(card.toJSONValue())))
            let copy = try XCTUnwrap(FSRSCard.fromJSONValue(json, id: card.id, itemKind: .word))
            XCTAssertTrue(card.matchesReview(copy))
            var other = copy
            other.turn += 1
            XCTAssertFalse(card.matchesReview(other))
            other = copy
            other.id = "w_rock"
            XCTAssertFalse(card.matchesReview(other))
        }
    }

    func testImmediateRetryStaysDueAcrossMarkdownRounding() throws {
        let fs = MemoryFileSystem()
        let front = FrontMatter(kind: "notes", document: "Gravity.md", fingerprint: book.fingerprint)
        let card = FSRSCard.initial(id: "n_stone", itemKind: .note, now: now - 400_000)
        let index = LibraryIndex(documents: [book])
        var package = SidecarPackage.empty(identity: front)
        package.notes.notes = [NoteEntry(id: card.id, quote: "a stone", body: "It falls.")]
        for fraction in [0.0057, 0.006, 0.0087, 0.014, 0.0156, 0.0199] {
            let instant = now + fraction
            let retry = FSRSScheduler.schedule(card, grade: .forgot, now: instant)
            var state = LearningState.empty
            state.cards[card.id] = retry
            try LearningStore.save(state, to: path, fs: fs)
            package.notes.notes[0].extras["fsrs"] = retry.toJSONValue()
            try package.write(to: book.sidecarPath, fs: fs)
            let scheduled = LibraryLearningIndex.loadAllScheduledCards(index: index, fs: fs)
            XCTAssertEqual(scheduled.first?.card, retry)
            XCTAssertEqual(LibraryLearningIndex.dueItems(in: scheduled, now: instant).count, 1)
            XCTAssertEqual(FSRSScheduler.dueCards([retry], now: instant), [retry])
            XCTAssertTrue(LibraryLearningIndex.dueItems(in: scheduled, now: instant - 1).isEmpty)
        }
    }

    func testAnEditedAnswerWithAnUnchangedScheduleCannotReceiveTheOldGrade() throws {
        let fs = MemoryFileSystem()
        let card = FSRSCard.initial(id: "n_stone", itemKind: .note, now: now - 400_000)
        let note = NoteEntry(id: card.id, quote: "a stone", body: "A stone falls.")
        let source = DueReviewEntry(bookFingerprint: book.fingerprint, bookTitle: book.title,
                                    bookPath: book.bookPath, sidecarPath: book.sidecarPath,
                                    vaultBookFolder: nil, card: card, note: note)
        let graded = FSRSScheduler.schedule(card, grade: .good, now: now)
        let front = FrontMatter(kind: "notes", document: "Gravity.md", fingerprint: book.fingerprint)
        var package = SidecarPackage.empty(identity: front)
        var revised = note
        revised.body = "It keeps moving sideways."
        revised.extras["fsrs"] = card.toJSONValue()
        package.notes.notes = [revised]
        try package.write(to: book.sidecarPath, fs: fs)
        let file = Paths.join(book.sidecarPath, "notes.md")
        let before = try fs.read(file)
        XCTAssertThrowsError(try LibraryLearningIndex.saveCardUpdate(
            graded, replacing: card, source: source, bookEntry: book, fs: fs
        )) { error in
            XCTAssertEqual(error as? LearningStore.ReviewError, .sourceChanged)
        }
        XCTAssertFalse(fs.exists(path))
        XCTAssertEqual(try fs.read(file), before)
        revised = note
        revised.extras["question"] = .string("Where did it land?")
        XCTAssertFalse(source.matchesSource(note: revised, word: nil))
        revised = note
        revised.quote = "a falling stone"
        XCTAssertFalse(source.matchesSource(note: revised, word: nil))
        revised = note
        revised.extras["color"] = .number(2)
        XCTAssertTrue(source.matchesSource(note: revised, word: nil))
    }

    func testWordReviewChecksTheVisibleSentenceAndMeaning() {
        let card = FSRSCard.initial(id: "w_stone", itemKind: .word, now: now)
        let lookup = LookupEntry(id: "l_stone", quote: "stone", sentence: "The stone falls.", date: "")
        let word = WordEntry(id: card.id, word: "stone", definition: "A rock.", lookups: [lookup])
        let source = DueReviewEntry(bookFingerprint: book.fingerprint, bookTitle: book.title,
                                    bookPath: book.bookPath, sidecarPath: book.sidecarPath,
                                    vaultBookFolder: nil, card: card, word: word)
        var fresh = word
        fresh.lookups.append(LookupEntry(id: "l_other", quote: "stone", sentence: "A second stone.", date: ""))
        XCTAssertTrue(source.matchesSource(note: nil, word: fresh))
        fresh.lookups[0].sentence = "The stone rises."
        XCTAssertFalse(source.matchesSource(note: nil, word: fresh))
        fresh = word
        fresh.definition = "A unit of weight."
        XCTAssertFalse(source.matchesSource(note: nil, word: fresh))
    }

    func testClosedBookUpdatesOnlyTheChosenCommentEvenWithNoLearningFile() throws {
        let fs = MemoryFileSystem()
        let front = FrontMatter(kind: "notes", document: "Gravity.md", fingerprint: book.fingerprint)
        let card = FSRSCard.initial(id: "n_fall", itemKind: .note, now: now - 400_000)
        let word = FSRSCard.initial(id: "w_stone", itemKind: .word, now: now - 500_000)
        var package = SidecarPackage.empty(identity: front)
        package.notes.notes = [NoteEntry(id: card.id, quote: "fall", body: "The stone falls.")]
        package.notes.notes[0].extras = ["custom": .string("keep"), "fsrs": card.toJSONValue()]
        package.words.words = [WordEntry(id: word.id, word: "stone", definition: "A rock.")]
        package.words.words[0].extras["fsrs"] = word.toJSONValue()
        try package.write(to: book.sidecarPath, fs: fs)
        let notes = Paths.join(book.sidecarPath, "notes.md")
        let words = Paths.join(book.sidecarPath, "words.md")
        let savedWords = try fs.read(words)
        let text = try fs.readString(notes).replacingOccurrences(of: "\n", with: "\r\n") + "A private postscript.  \r\n"
        try fs.writeString(notes, text)
        let after = FSRSScheduler.schedule(card, grade: .good, now: now)
        try LibraryLearningIndex.saveCardUpdate(after, replacing: card, bookEntry: book, fs: fs)
        let saved = try fs.readString(notes)
        XCTAssertEqual(saved, text.replacingOccurrences(of: card.toJSONValue().compactJSON(), with: after.toJSONValue().compactJSON()))
        XCTAssertEqual(try fs.read(words), savedWords)
        XCTAssertEqual(LearningStore.load(from: path, fs: fs).cards[card.id], after)
        let due = LibraryLearningIndex.loadAllDueItems(index: LibraryIndex(documents: [book]), now: now, fs: fs)
        XCTAssertEqual(due.map(\.card.id), [word.id])
        let next = FSRSScheduler.schedule(word, grade: .easy, now: now)
        try LibraryLearningIndex.saveCardUpdate(next, replacing: word, bookEntry: book, fs: fs)
        XCTAssertEqual(try fs.readString(notes), saved)
        XCTAssertEqual(try SidecarPackage.read(from: book.sidecarPath, fs: fs).words.words.first?.extras["fsrs"], next.toJSONValue())
    }

    func testUnreadableOrNewerSchedulesSurviveAStaleGrade() throws {
        let fs = MemoryFileSystem()
        try fs.createDirectory(book.sidecarPath)
        let card = FSRSCard.initial(id: "n_fall", itemKind: .note, now: now - 400_000)
        let next = FSRSScheduler.schedule(card, grade: .good, now: now)
        let partial = Data("{\"cards\":".utf8)
        try fs.write(path, partial)
        XCTAssertThrowsError(try LearningStore.saveReview(next, replacing: card, mirrored: nil, to: path, fs: fs))
        XCTAssertEqual(try fs.read(path), partial)
        var existing = LearningState.empty
        existing.cards[card.id] = FSRSScheduler.schedule(card, grade: .hard, now: now)
        try LearningStore.save(existing, to: path, fs: fs)
        XCTAssertThrowsError(try LearningStore.saveReview(next, replacing: card, mirrored: nil, to: path, fs: fs)) {
            guard case LearningStore.ReviewError.changed = $0 else { return XCTFail("Unexpected error \($0)") }
        }
        XCTAssertEqual(LearningStore.load(from: path, fs: fs), existing)
    }

    func testMetadataFailureRestoresThePreviousScheduleAndAllowsOneRetry() throws {
        let fs = MemoryFileSystem()
        let card = FSRSCard.initial(id: "w_stone", itemKind: .word, now: now - 400_000)
        var original = LearningState.empty
        original.cards[card.id] = card
        original.reentry.recallDraft = "Keep this draft."
        try LearningStore.save(original, to: path, fs: fs)
        let priorBytes = try fs.read(path)
        let grade = FSRSScheduler.schedule(card, grade: .forgot, now: now)
        XCTAssertThrowsError(try LearningStore.saveReview(grade, replacing: card, mirrored: nil, to: path, fs: fs) {
            throw ReaderFailure("Could not write words.md")
        })
        XCTAssertEqual(try fs.read(path), priorBytes)
        try LearningStore.saveReview(grade, replacing: card, mirrored: nil, to: path, fs: fs)
        let saved = LearningStore.load(from: path, fs: fs)
        XCTAssertEqual(saved.cards[card.id]?.turn, 1)
        XCTAssertEqual(saved.reentry.recallDraft, original.reentry.recallDraft)
        XCTAssertThrowsError(try LearningStore.saveReview(grade, replacing: card, mirrored: nil, to: path, fs: fs))
    }

    func testMissingOrAmbiguousCommentsDoNotCreateAReview() throws {
        let fs = MemoryFileSystem()
        try fs.createDirectory(book.sidecarPath)
        let notes = Paths.join(book.sidecarPath, "notes.md")
        let card = FSRSCard.initial(id: "n_fall", itemKind: .note, now: now)
        for text in ["A personal note.", String(repeating: "<!-- reader {\"id\":\"n_fall\"} -->\n", count: 2)] {
            try fs.writeString(notes, text)
            XCTAssertThrowsError(try LibraryLearningIndex.saveCardUpdate(card, bookEntry: book, fs: fs))
            XCTAssertEqual(try fs.readString(notes), text)
            XCTAssertFalse(fs.exists(path))
        }
    }

    func testDuplicatingAnEntryDuringReviewDoesNotPickAnArbitraryAnswer() throws {
        let fs = MemoryFileSystem()
        let card = FSRSCard.initial(id: "n_fall", itemKind: .note, now: now - 400_000)
        let other = FSRSCard.initial(id: "n_other", itemKind: .note, now: now - 500_000)
        let front = FrontMatter(kind: "notes", document: "Gravity.md", fingerprint: book.fingerprint)
        var package = SidecarPackage.empty(identity: front)
        var note = NoteEntry(id: card.id, quote: "fall", body: "The stone falls.")
        note.extras["fsrs"] = card.toJSONValue()
        var next = NoteEntry(id: other.id, quote: "also", body: "The Moon also falls.")
        next.extras["fsrs"] = other.toJSONValue()
        var copy = note
        copy.body = "An alternative answer."
        package.notes.notes = [note, copy, next]
        try package.write(to: book.sidecarPath, fs: fs)
        let path = Paths.join(book.sidecarPath, "notes.md")
        let before = try fs.read(path)
        let entry = DueReviewEntry(bookFingerprint: book.fingerprint, bookTitle: book.title,
                                   bookPath: book.bookPath, sidecarPath: book.sidecarPath,
                                   vaultBookFolder: nil, card: card, note: note)
        do {
            _ = try LibraryLearningIndex.validatedSource(entry, in: book, fs: fs)
            return XCTFail("The source needs to be unique before grading.")
        } catch LearningStore.ReviewError.missingSource {}
        let due = LibraryLearningIndex.loadAllDueItems(index: LibraryIndex(documents: [book]), now: now, fs: fs)
        XCTAssertEqual(due.map(\.card.id), [other.id])
        XCTAssertEqual(try fs.read(path), before)
        XCTAssertFalse(fs.exists(self.path))
    }
}
