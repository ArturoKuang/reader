import Foundation
import ReaderFormats
import ReaderModels

public enum LearningStore {
    public enum ReviewError: Error {
        case missingSource
        case changed
        case sourceChanged
    }

    public static func filePath(directory: String, usesVault: Bool, bookFolder: String?) -> String {
        if usesVault, let bookFolder, !bookFolder.isEmpty {
            return Paths.join(bookFolder, ".reader-learning.json")
        }
        return Paths.join(directory, "learning.json")
    }

    public static func load(from path: String, fs: FileSystem) -> LearningState {
        guard fs.exists(path),
              let data = try? fs.read(path),
              let decoded = try? JSONDecoder().decode(LearningState.self, from: data) else {
            return .empty
        }
        return decoded
    }

    public static func save(_ state: LearningState, to path: String, fs: FileSystem) throws {
        try fs.createDirectory(Paths.parent(path))
        try fs.write(path, try encode(state))
    }

    private static func encode(_ state: LearningState) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(state)
    }

    /// A failed read must never turn a grade into an empty replacement schedule.
    /// Compare at the precision stored in Markdown, including when undoing a lapse.
    public static func saveReview(
        _ card: FSRSCard, replacing expected: FSRSCard?, mirrored: JSONValue?,
        to path: String, fs: FileSystem, updateMetadata: () throws -> Void = {}
    ) throws {
        let original = fs.exists(path) ? try fs.read(path) : nil
        var state = try original.map { try JSONDecoder().decode(LearningState.self, from: $0) } ?? .empty
        var current = state.cards[card.id]
        if let mirrored, let remote = FSRSCard.fromJSONValue(mirrored, id: card.id, itemKind: card.itemKind),
           shouldPrefer(candidate: remote, over: current) {
            current = remote
        }
        if let expected, current?.matchesReview(expected) != true || expected.id != card.id {
            throw ReviewError.changed
        }
        state.cards[card.id] = card
        let updated = try encode(state)
        try fs.write(path, updated)
        do {
            try updateMetadata()
        } catch {
            // A closed book needs both writes. Leave a concurrent edit alone.
            if try fs.read(path) == updated {
                if let original { try fs.write(path, original) } else { try fs.remove(path) }
            }
            throw error
        }
    }

    /// Merges newer `extras["fsrs"]` cards from synced notes/words into `state`,
    /// and prunes cards whose backing note or word no longer exists.
    public static func reconcile(_ state: inout LearningState, notes: [NoteEntry], words: [WordEntry]) {
        reconcile(&state, notesByID: Dictionary(grouping: notes, by: \.id), wordsByID: Dictionary(grouping: words, by: \.id))
    }

    fileprivate static func reconcile(
        _ state: inout LearningState, notesByID: [String: [NoteEntry]], wordsByID: [String: [WordEntry]]
    ) {
        for group in notesByID.values where group.count == 1 {
            guard let note = group.first, let extra = note.extras["fsrs"],
                  let remote = FSRSCard.fromJSONValue(extra, id: note.id, itemKind: .note) else { continue }
            if shouldPrefer(candidate: remote, over: state.cards[note.id]) {
                state.cards[note.id] = remote
            }
        }
        for group in wordsByID.values where group.count == 1 {
            guard let word = group.first, let extra = word.extras["fsrs"],
                  let remote = FSRSCard.fromJSONValue(extra, id: word.id, itemKind: .word) else { continue }
            if shouldPrefer(candidate: remote, over: state.cards[word.id]) {
                state.cards[word.id] = remote
            }
        }

        state.cards = state.cards.filter { id, card in
            switch card.itemKind {
            case .note: return notesByID[id] != nil
            case .word: return wordsByID[id] != nil
            }
        }
    }

    /// Mirrors active FSRS-6 cards back onto `NoteEntry.extras["fsrs"]` / `WordEntry.extras["fsrs"]`
    /// so TailDrive sync carries review state automatically without changing wire schemas.
    @discardableResult
    public static func applyExtras(from state: LearningState, to package: inout SidecarPackage, only item: String? = nil) -> Bool {
        var changed = false
        for index in package.notes.notes.indices {
            let id = package.notes.notes[index].id
            if let item, item != id { continue }
            let next = state.cards[id].flatMap { $0.itemKind == .note ? $0.toJSONValue() : nil }
            if package.notes.notes[index].extras["fsrs"] != next {
                package.notes.notes[index].extras["fsrs"] = next
                changed = true
            }
        }
        for index in package.words.words.indices {
            let id = package.words.words[index].id
            if let item, item != id { continue }
            let next = state.cards[id].flatMap { $0.itemKind == .word ? $0.toJSONValue() : nil }
            if package.words.words[index].extras["fsrs"] != next {
                package.words.words[index].extras["fsrs"] = next
                changed = true
            }
        }
        return changed
    }

    private static func shouldPrefer(candidate: FSRSCard, over existing: FSRSCard?) -> Bool {
        guard let existing else { return true }
        if candidate.turn != existing.turn { return candidate.turn > existing.turn }
        // The same turn in a Markdown comment can round up by milliseconds.
        // Keep the precise local schedule when the saved fields agree.
        return candidate.lastReviewedAt > existing.lastReviewedAt && !candidate.matchesReview(existing)
    }
}

public extension DueReviewEntry {
    /// Compare what the reader saw. Formatting, sync metadata and a new
    /// unrelated lookup must not invalidate an answer.
    func matchesSource(note latestNote: NoteEntry?, word latestWord: WordEntry?) -> Bool {
        if isWord {
            guard let word, let latestWord, latestWord.id == card.id, word.word == latestWord.word else { return false }
            let before = WordReviewCue(word)
            let after = WordReviewCue(latestWord)
            return before.prompt == after.prompt && before.answer == after.answer && before.meaning == after.meaning
        }
        guard let note, let latestNote, latestNote.id == card.id else { return false }
        return note.body == latestNote.body && note.quote == latestNote.quote
            && note.extras["question"]?.string == latestNote.extras["question"]?.string
    }
}

public enum LibraryLearningIndex {
    public static func loadAllDueItems(
        index: LibraryIndex,
        now: TimeInterval,
        fs: FileSystem
    ) -> [DueReviewEntry] {
        dueItems(in: loadAllScheduledCards(index: index, fs: fs), now: now)
    }

    /// Take the due count, active prompt and upcoming dates from one library snapshot.
    public static func dueItems(in entries: [DueReviewEntry], now: TimeInterval) -> [DueReviewEntry] {
        entries.filter { $0.card.isDue(at: now) }.sorted { lhs, rhs in
            if lhs.card.retry != rhs.card.retry { return !lhs.card.retry && rhs.card.retry }
            if lhs.card.retry && lhs.card.lastReviewedAt != rhs.card.lastReviewedAt {
                return lhs.card.lastReviewedAt < rhs.card.lastReviewedAt
            }
            if lhs.card.dueAt != rhs.card.dueAt { return lhs.card.dueAt < rhs.card.dueAt }
            return lhs.id < rhs.id
        }
    }

    public static func loadAllScheduledCards(
        index: LibraryIndex,
        fs: FileSystem
    ) -> [DueReviewEntry] {
        var entries: [DueReviewEntry] = []
        for book in index.documents {
            let usesVault = book.vaultBookFolder != nil
            let path = LearningStore.filePath(
                directory: book.sidecarPath,
                usesVault: usesVault,
                bookFolder: book.vaultBookFolder
            )
            var state = LearningStore.load(from: path, fs: fs)
            let loaded = loadNotesAndWords(for: book, fs: fs)
            // A copied Markdown block can repeat an ID. Leave its schedule
            // intact but don't offer either answer until the ID is unique.
            let notesByID = Dictionary(grouping: loaded.notes, by: \.id)
            let wordsByID = Dictionary(grouping: loaded.words, by: \.id)
            LearningStore.reconcile(&state, notesByID: notesByID, wordsByID: wordsByID)
            for card in state.cards.values {
                let matches = card.itemKind == .note ? notesByID[card.id]?.count : wordsByID[card.id]?.count
                guard matches == 1 else { continue }
                entries.append(DueReviewEntry(
                    bookFingerprint: book.fingerprint,
                    bookTitle: book.title,
                    bookPath: book.bookPath,
                    sidecarPath: book.sidecarPath,
                    vaultBookFolder: book.vaultBookFolder,
                    card: card,
                    note: card.itemKind == .note ? notesByID[card.id]?.first : nil,
                    word: card.itemKind == .word ? wordsByID[card.id]?.first : nil,
                    scenarios: state.cachedScenarios[card.id] ?? []
                ))
            }
        }
        return entries.sorted { $0.card.dueAt < $1.card.dueAt }
    }

    public static func loadCrossBookNotes(
        excludingFingerprint: String,
        index: LibraryIndex,
        fs: FileSystem
    ) -> [CrossBookNote] {
        var result: [CrossBookNote] = []
        for book in index.documents where book.fingerprint != excludingFingerprint {
            let loaded = loadNotesAndWords(for: book, fs: fs)
            for note in loaded.notes where !note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result.append(CrossBookNote(
                    bookFingerprint: book.fingerprint,
                    bookTitle: book.title,
                    bookPath: book.bookPath,
                    sidecarPath: book.sidecarPath,
                    vaultBookFolder: book.vaultBookFolder,
                    note: note
                ))
            }
        }
        return result
    }

    /// A note or word can change without a new scheduling turn. When saving a
    /// closed book, compare against the exact Markdown about to be updated.
    public static func validatedSource(
        _ entry: DueReviewEntry, in book: LibraryEntry, fs: FileSystem
    ) throws -> DueReviewEntry {
        guard book.fingerprint == entry.bookFingerprint else { throw LearningStore.ReviewError.missingSource }
        if book.vaultBookFolder != nil {
            let loaded = loadNotesAndWords(for: book, fs: fs)
            return try validatedSource(entry, notes: loaded.notes, words: loaded.words)
        } else {
            let path = Paths.join(book.sidecarPath, entry.isWord ? "words.md" : "notes.md")
            return try validatedSource(entry, markdown: fs.readString(path))
        }
    }

    private static func validatedSource(_ entry: DueReviewEntry, markdown: String) throws -> DueReviewEntry {
        if entry.isWord {
            return try validatedSource(entry, notes: [], words: WordsDocument.parse(markdown).words)
        }
        return try validatedSource(entry, notes: NotesDocument.parse(markdown).notes, words: [])
    }

    private static func validatedSource(
        _ entry: DueReviewEntry, notes: [NoteEntry], words: [WordEntry]
    ) throws -> DueReviewEntry {
        var latest = entry
        let matchedNotes = entry.isWord ? [] : notes.filter { $0.id == entry.card.id }
        let matchedWords = entry.isWord ? words.filter { $0.id == entry.card.id } : []
        guard matchedNotes.count + matchedWords.count == 1 else { throw LearningStore.ReviewError.missingSource }
        latest.note = matchedNotes.first
        latest.word = matchedWords.first
        guard entry.matchesSource(note: latest.note, word: latest.word) else { throw LearningStore.ReviewError.sourceChanged }
        return latest
    }

    public static func saveCardUpdate(
        _ card: FSRSCard,
        replacing expected: FSRSCard? = nil,
        source: DueReviewEntry? = nil,
        bookEntry: LibraryEntry,
        fs: FileSystem
    ) throws {
        if let source, source.card.id != card.id || source.card.itemKind != card.itemKind
            || source.bookFingerprint != bookEntry.fingerprint {
            throw LearningStore.ReviewError.missingSource
        }
        let usesVault = bookEntry.vaultBookFolder != nil
        let learningPath = LearningStore.filePath(
            directory: bookEntry.sidecarPath,
            usesVault: usesVault,
            bookFolder: bookEntry.vaultBookFolder
        )
        if usesVault {
            if let source { _ = try validatedSource(source, in: bookEntry, fs: fs) }
            try LearningStore.saveReview(card, replacing: expected, mirrored: nil, to: learningPath, fs: fs)
            return
        }

        // Only the reviewed item's comment changes. Re-rendering the whole package
        // here could drop unrelated cards found only in Markdown or rewrite edits.
        let path = Paths.join(bookEntry.sidecarPath, card.itemKind == .note ? "notes.md" : "words.md")
        let text = try fs.readString(path)
        if let source { _ = try validatedSource(source, markdown: text) }
        var lines = MarkdownText.rawLines(text)
        var match: (index: Int, metadata: [String: JSONValue])?
        for (i, line) in lines.enumerated() {
            guard let metadata = ReaderComment.parse(line: line.text)?.object,
                  metadata["id"]?.string == card.id, metadata["lookup"] == nil else { continue }
            guard match == nil else { throw LearningStore.ReviewError.missingSource }
            match = (i, metadata)
        }
        guard let match else { throw LearningStore.ReviewError.missingSource }
        try LearningStore.saveReview(
            card, replacing: expected, mirrored: match.metadata["fsrs"], to: learningPath, fs: fs
        ) {
            var metadata = match.metadata
            metadata["fsrs"] = card.toJSONValue()
            let line = lines[match.index]
            let comment = line.text.trimmingCharacters(in: .whitespaces)
            let updated = line.text.replacingOccurrences(of: comment, with: ReaderComment.render(.object(metadata)))
            lines[match.index] = .init(text: updated, lineEnding: line.lineEnding)
            guard try fs.read(path) == Data(text.utf8) else { throw LearningStore.ReviewError.changed }
            try fs.writeString(path, MarkdownText.joinRawVerbatim(lines))
        }
    }

    private static func loadNotesAndWords(
        for book: LibraryEntry,
        fs: FileSystem
    ) -> (notes: [NoteEntry], words: [WordEntry]) {
        if let folder = book.vaultBookFolder, fs.isDirectory(folder) {
            let vaultSettings = VaultBookSettings.load(bookFolder: folder, fs: fs)
            let notesDir = Paths.join(folder, vaultSettings.notesFolder)
            var notes: [NoteEntry] = []
            if fs.isDirectory(notesDir), let files = try? fs.list(notesDir) {
                for file in files.sorted() where file.hasSuffix(".md") {
                    guard let text = try? fs.readString(Paths.join(notesDir, file)) else { continue }
                    for block in VaultNoteFile.blocks(text) {
                        notes.append(NoteEntry(
                            id: block.id,
                            quote: block.quote,
                            body: block.body
                        ))
                    }
                }
            }
            var words: [WordEntry] = []
            for relative in [vaultSettings.vocabularyFile ?? "learner/vocabulary.md", "words.md"] {
                guard !relative.isEmpty, let text = try? fs.readString(Paths.join(folder, relative)) else { continue }
                for entry in VocabularyFile.parse(text) {
                    words.append(WordEntry(
                        id: entry.readerOwned ? entry.id : "w_" + WordStore.normalize(entry.word),
                        word: entry.word,
                        definition: entry.meaning,
                        explanation: entry.plainLanguage,
                        lookups: [LookupEntry(
                            id: "l_\(entry.id)",
                            page: entry.page,
                            section: entry.chapter.map { "Chapter \($0)" },
                            quote: entry.word,
                            sentence: entry.bookContext,
                            date: entry.added
                        )]
                    ))
                }
                if !words.isEmpty { break }
            }
            return (notes, words)
        }

        guard fs.isDirectory(book.sidecarPath),
              let package = try? SidecarPackage.read(from: book.sidecarPath, fs: fs) else {
            return ([], [])
        }
        return (package.notes.notes, package.words.words)
    }
}
