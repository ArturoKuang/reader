import Foundation
import ReaderFormats
import ReaderModels

public enum LearningStore {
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
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try fs.write(path, try encoder.encode(state))
    }

    /// Merges newer `extras["fsrs"]` cards from synced notes/words into `state`,
    /// and prunes cards whose backing note or word no longer exists.
    public static func reconcile(_ state: inout LearningState, notes: [NoteEntry], words: [WordEntry]) {
        let notesByID = Dictionary(uniqueKeysWithValues: notes.map { ($0.id, $0) })
        let wordsByID = Dictionary(uniqueKeysWithValues: words.map { ($0.id, $0) })

        for note in notes {
            guard let extra = note.extras["fsrs"],
                  let remote = FSRSCard.fromJSONValue(extra, id: note.id, itemKind: .note) else { continue }
            if shouldPrefer(candidate: remote, over: state.cards[note.id]) {
                state.cards[note.id] = remote
            }
        }
        for word in words {
            guard let extra = word.extras["fsrs"],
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
    public static func applyExtras(from state: LearningState, to package: inout SidecarPackage) -> Bool {
        var changed = false
        for index in package.notes.notes.indices {
            let id = package.notes.notes[index].id
            let next = state.cards[id].flatMap { $0.itemKind == .note ? $0.toJSONValue() : nil }
            if package.notes.notes[index].extras["fsrs"] != next {
                package.notes.notes[index].extras["fsrs"] = next
                changed = true
            }
        }
        for index in package.words.words.indices {
            let id = package.words.words[index].id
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
        return candidate.lastReviewedAt > existing.lastReviewedAt
    }
}

public enum LibraryLearningIndex {
    public static func loadAllDueItems(
        index: LibraryIndex,
        now: TimeInterval,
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
            LearningStore.reconcile(&state, notes: loaded.notes, words: loaded.words)
            let notesByID = Dictionary(uniqueKeysWithValues: loaded.notes.map { ($0.id, $0) })
            let wordsByID = Dictionary(uniqueKeysWithValues: loaded.words.map { ($0.id, $0) })
            for card in FSRSScheduler.dueCards(Array(state.cards.values), now: now) {
                entries.append(DueReviewEntry(
                    bookFingerprint: book.fingerprint,
                    bookTitle: book.title,
                    bookPath: book.bookPath,
                    sidecarPath: book.sidecarPath,
                    vaultBookFolder: book.vaultBookFolder,
                    card: card,
                    note: card.itemKind == .note ? notesByID[card.id] : nil,
                    word: card.itemKind == .word ? wordsByID[card.id] : nil,
                    scenarios: state.cachedScenarios[card.id] ?? []
                ))
            }
        }
        return entries.sorted { lhs, rhs in
            if lhs.card.retry != rhs.card.retry { return !lhs.card.retry && rhs.card.retry }
            if lhs.card.retry && rhs.card.retry { return lhs.card.lastReviewedAt < rhs.card.lastReviewedAt }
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
            LearningStore.reconcile(&state, notes: loaded.notes, words: loaded.words)
            let notesByID = Dictionary(uniqueKeysWithValues: loaded.notes.map { ($0.id, $0) })
            let wordsByID = Dictionary(uniqueKeysWithValues: loaded.words.map { ($0.id, $0) })
            for card in state.cards.values {
                entries.append(DueReviewEntry(
                    bookFingerprint: book.fingerprint,
                    bookTitle: book.title,
                    bookPath: book.bookPath,
                    sidecarPath: book.sidecarPath,
                    vaultBookFolder: book.vaultBookFolder,
                    card: card,
                    note: card.itemKind == .note ? notesByID[card.id] : nil,
                    word: card.itemKind == .word ? wordsByID[card.id] : nil,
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

    public static func saveCardUpdate(
        _ card: FSRSCard,
        bookEntry: LibraryEntry,
        fs: FileSystem
    ) throws {
        let usesVault = bookEntry.vaultBookFolder != nil
        let learningPath = LearningStore.filePath(
            directory: bookEntry.sidecarPath,
            usesVault: usesVault,
            bookFolder: bookEntry.vaultBookFolder
        )
        var state = LearningStore.load(from: learningPath, fs: fs)
        state.cards[card.id] = card
        try LearningStore.save(state, to: learningPath, fs: fs)

        guard !usesVault, fs.isDirectory(bookEntry.sidecarPath) else { return }
        var package = try SidecarPackage.read(from: bookEntry.sidecarPath, fs: fs)
        if LearningStore.applyExtras(from: state, to: &package) {
            try package.write(to: bookEntry.sidecarPath, fs: fs)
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
