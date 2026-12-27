import AppKit
import ReaderCore

/// What the card beside one selection shows. It asks the tutor only after the reader does.
final class PassageHelpModel: ObservableObject {
    enum Phase: Equatable { case offer, thinking, answer, writing }

    struct Turn: Identifiable, Equatable {
        let id = UUID()
        /// Nil for "Another way", which the reader did not type.
        var question: String?
        var answer: HelpAnswer?
        var failure: AIErrorDiagnostic?
    }

    struct Gloss: Equatable {
        var meaning: String
        /// What the word means in this sentence. Empty for a plain dictionary entry.
        var here = ""
        var partOfSpeech = ""
        var provider: String?
    }

    let selection: SelectionContext
    let size: HelpSize
    private weak var session: ReaderSession?

    @Published private(set) var phase = Phase.offer
    @Published private(set) var related: [RelatedNote] = []
    @Published private(set) var pieces: [HelpPiece] = []
    @Published private(set) var gloss: Gloss?
    @Published private(set) var turns: [Turn] = []
    @Published private(set) var failure: AIErrorDiagnostic?
    @Published private(set) var comparing = false
    @Published var asking = false
    /// The earlier note open in a preview.
    @Published var peeking: RelatedNote?
    @Published var draft = ""
    /// The reader's own question and words. Kept when they step back to the explanation.
    @Published var question = ""
    @Published var words = ""

    var onClose: (() -> Void)?
    /// The new note's id, once its words are in the book.
    var onKept: ((String) -> Void)?

    private var beforeWriting = Phase.answer
    private var runner: CommandRunning?
    private var task: Task<Void, Never>?
    private var generation = 0

    init(selection: SelectionContext, session: ReaderSession, size: HelpSize? = nil) {
        self.selection = selection
        self.session = session
        self.size = size ?? HelpSize.of(selection.text)
        if let unfinished = session.unfinishedNotes.removeValue(forKey: selection.text) { (question, words) = unfinished }
        NoteShelf.shared.find(for: selection.text, in: session) { [weak self] in self?.related = $0 }
    }

    deinit { stop() }

    var term: String {
        selection.text.replacingOccurrences(of: #"-\s*\n\s*"#, with: "", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    }

    var fingerprint: String { session?.fingerprint ?? "" }

    var offerTitle: String {
        switch size {
        case .word: return "What it means here"
        case .sentence: return "Say it plainly"
        case .argument: return "Show the steps"
        }
    }

    var thinkingTitle: String {
        switch size {
        case .word: return "Looking at how it’s used"
        case .sentence: return "Taking the sentence apart"
        case .argument: return "Following the argument"
        }
    }

    var isWaiting: Bool { turns.last.map { $0.answer == nil && $0.failure == nil } ?? false }
    var hasDraftNote: Bool { phase == .writing && words.contains { !$0.isWhitespace } }
    var canOfferAnotherWay: Bool { size == .sentence && !pieces.isEmpty && !turns.contains { $0.question == nil } }

    func stop() {
        generation += 1
        task?.cancel()
        runner?.cancel()
        task = nil
        runner = nil
    }

    func close() {
        stop()
        onClose?()
    }

    /// Words the reader did not keep wait here until help opens on this passage again.
    func putAside() {
        session?.unfinishedNotes[selection.text] = words.contains { !$0.isWhitespace } ? (question, words) : nil
    }

    /// Something other than the reader is closing the card, so the words they were writing are kept.
    @discardableResult
    func keepUnfinished() -> String? {
        guard hasDraftNote else { return nil }
        let id = saveNote()
        if id != nil { session?.showToast("Kept your note") }
        return id
    }

    private func saveNote() -> String? {
        let id = session?.addNote(to: selection, body: NoteQuestion.join(question: question, body: words), ai: false, provider: nil)
        if id != nil { (question, words) = ("", "") }
        return id
    }

    /// Look Up shows the Mac's own dictionary first, which needs no tutor.
    func consultDictionary() {
        guard size == .word, phase == .offer else { return }
        gloss = Gloss(meaning: ReaderSession.dictionaryMeaning(of: term) ?? "")
    }

    // MARK: - Explaining

    func start() {
        guard phase == .offer || failure != nil, let session else { return }
        failure = nil
        if size == .word { return startWord(session) }
        if let ready = session.helpCache.pieces(for: selection.text, size: size) {
            pieces = ready
            phase = .answer
            return
        }
        phase = .thinking
        run(.help(size), wholeBook: false, partial: { [weak self] text in
            guard let self else { return }
            let ready = PassageHelp.pieces(from: text)
            if !ready.isEmpty {
                self.pieces = ready
                self.phase = .answer
            }
        }, done: { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let text):
                self.pieces = PassageHelp.pieces(from: text)
                self.session?.helpCache.store(self.pieces, for: self.selection.text, size: self.size)
            case .failure(let problem):
                self.failure = problem
            }
            if self.phase == .thinking { self.phase = .answer }
        })
    }

    /// The dictionary answers at once from this Mac. The tutor then says what the word means here.
    private func startWord(_ session: ReaderSession) {
        let kept = session.words.first { WordStore.normalize($0.word) == WordStore.normalize(term) }
        let entry = ReaderSession.dictionaryMeaning(of: term)
        if let kept, let here = kept.explanation, !here.isEmpty, kept.lookups.contains(where: { $0.sentence == sentence }) {
            gloss = Gloss(meaning: WordStore.effectiveDefinition(for: kept), here: here, partOfSpeech: kept.partOfSpeech ?? "", provider: kept.explanationProvider)
            phase = .answer
            return
        }
        gloss = entry.map { Gloss(meaning: $0) }
        phase = .thinking
        stop()
        let run = generation
        let env = AppEnvironment.current
        let runner = env.makeCommandRunner()
        self.runner = runner
        let settings = env.settings.load()
        let title = session.bookURL.deletingPathExtension().lastPathComponent
        let section = selection.section ?? session.sectionTitle
        task = Task.detached(priority: .userInitiated) { [weak self, term, sentence, selection] in
            let result = await ReaderSession.meaning(of: term, in: sentence, selection: selection, title: title, section: section, settings: settings, runner: runner)
            await MainActor.run {
                guard let self, self.generation == run else { return }
                switch result {
                case .success(let outcome):
                    let meaning = outcome.result.definition.isEmpty ? entry ?? "" : outcome.result.definition
                    self.gloss = Gloss(meaning: meaning, here: outcome.result.inContext, partOfSpeech: outcome.result.partOfSpeech, provider: outcome.providerLabel)
                case .failure(let problem):
                    self.failure = problem
                }
                if self.phase == .thinking { self.phase = .answer }
            }
        }
    }

    private var sentence: String { selection.sentence.isEmpty ? selection.text : selection.sentence }

    func anotherWay() {
        guard canOfferAnotherWay, !isWaiting else { return }
        ask(nil, purpose: .anotherWay, wholeBook: false)
    }

    func sendQuestion() {
        let asked = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asked.isEmpty, !isWaiting else { return }
        draft = ""
        asking = false
        ask(asked, purpose: .followUp(asked), wholeBook: true)
    }

    private func ask(_ question: String?, purpose: AIPurpose, wholeBook: Bool) {
        let history = conversation
        let turn = Turn(question: question)
        turns.append(turn)
        func settle(_ change: (inout Turn) -> Void) {
            if let index = turns.firstIndex(where: { $0.id == turn.id }) { change(&turns[index]) }
        }
        run(purpose, wholeBook: wholeBook, history: history, done: { result in
            switch result {
            case .success(let text): settle { $0.answer = PassageHelp.answer(from: text) }
            case .failure(let problem): settle { $0.failure = problem }
            }
        })
    }

    private var conversation: [ConversationTurn] {
        var history = [ConversationTurn(role: .user, text: PassageHelp.question(size))]
        if size == .word {
            history.append(ConversationTurn(role: .assistant, text: [gloss?.meaning, gloss?.here].compactMap(\.self).joined(separator: " ")))
        } else {
            history.append(ConversationTurn(role: .assistant, text: pieces.map { "> \($0.quote)\n\($0.plain)" }.joined(separator: "\n\n")))
        }
        for turn in turns {
            guard let answer = turn.answer else { continue }
            history.append(ConversationTurn(role: .user, text: turn.question ?? "Explain it another way."))
            history.append(ConversationTurn(role: .assistant, text: answer.text))
        }
        return history
    }

    private func run(
        _ purpose: AIPurpose, wholeBook: Bool, history: [ConversationTurn] = [],
        partial: @escaping (String) -> Void = { _ in }, done: @escaping (Result<String, AIErrorDiagnostic>) -> Void
    ) {
        guard let session else { return }
        stop()
        let run = generation
        let env = AppEnvironment.current
        let runner = env.makeCommandRunner()
        self.runner = runner
        let settings = env.settings.load()
        let requested = session.effectiveAskProvider
        let bookPath = session.bookURL.path
        let title = session.bookURL.deletingPathExtension().lastPathComponent
        let ready = session.bookText
        let pending = session.bookTextTask
        task = Task.detached(priority: .userInitiated) { [weak self, selection] in
            let directory = Paths.join(NSTemporaryDirectory(), "reader-help-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(atPath: directory) }
            var book = ready
            if book == nil { book = await pending?.value }
            if !wholeBook, let whole = book {
                let index = selection.cfi.flatMap { EPUBCFI(value: $0)?.spineIndex ?? MarkdownAnchor(value: $0)?.sectionIndex }
                book = PassageHelp.surroundings(of: selection.text, page: selection.page, index: index, in: whole)
            }
            let passage = BookPage(marker: selection.page.map { "p. \($0)" } ?? "p. 1", section: selection.section, text: selection.sentence.isEmpty ? selection.text : selection.sentence, page: selection.page)
            let resolved = ReaderSession.withResolvedCLIs(settings)
            let provider = ReaderSession.resolveUsableProvider(requested: requested, settings: resolved)
            let router = AIRouter(
                settings: resolved,
                openAIKey: ReaderSession.apiKey(for: .openai, chosen: provider),
                anthropicKey: ReaderSession.apiKey(for: .anthropic, chosen: provider),
                transport: env.http,
                runner: runner,
                onDelta: { text in
                    DispatchQueue.main.async {
                        if let self, self.generation == run { partial(text) }
                    }
                }
            )
            let result: Result<String, AIErrorDiagnostic>
            do {
                let reply = try await router.answer(
                    book: book ?? BookText(title: title, pages: [passage]),
                    focus: Focus(quote: selection.text, page: selection.page, section: selection.section, cfi: selection.cfi),
                    purpose: purpose, history: history, provider: provider, cliDirectory: directory,
                    originalBookPath: wholeBook ? bookPath : nil, fs: env.fs, timeout: 90
                )
                result = .success(reply.text)
            } catch {
                result = .failure(AIErrorDiagnostic.from(error, provider: provider))
            }
            await MainActor.run {
                if let self, self.generation == run { done(result) }
            }
        }
    }

    // MARK: - The reader's own words

    func write() {
        // The last thing the reader asked, never a question of ours.
        if question.isEmpty { question = turns.last { $0.question != nil }?.question ?? "" }
        asking = false
        comparing = false
        if phase != .writing { beforeWriting = phase == .offer ? .offer : .answer }
        phase = .writing
    }

    /// Shows what the passage says beside what the reader wrote. The judging is theirs.
    func compare() { comparing = true }

    func back() {
        comparing = false
        phase = beforeWriting
    }

    func keep() {
        guard hasDraftNote, let id = saveNote() else { return }
        close()
        onKept?(id)
    }

    func keepMeaning() {
        guard let session, let gloss else { return }
        session.keepWord(term, meaning: gloss.meaning, here: gloss.here, partOfSpeech: gloss.partOfSpeech, provider: gloss.provider, selection: selection)
        close()
    }

    /// Escape steps back one level. False when there is nothing left to step back from.
    func stepBack() -> Bool {
        if peeking != nil {
            peeking = nil
            return true
        }
        if asking {
            asking = false
            return true
        }
        if phase == .writing {
            back()
            return true
        }
        return false
    }
}

extension EarlierNote {
    /// "This book, page 12" or another book's title.
    func place(from here: String) -> String {
        let spot = position.page.map { "page \($0)" } ?? position.section
        guard fingerprint == here else { return bookTitle }
        return ["This book", spot].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// The reader's notes from every book, read when a selection first needs them.
final class NoteShelf {
    static let shared = NoteShelf()
    private let queue = DispatchQueue(label: "com.reader.note-shelf", qos: .userInitiated)
    private var entries: [LibraryEntry] = []
    private var notes: [EarlierNote] = []
    private var loadedAt = Date.distantPast

    /// Other books' files can change under a sync, so they are read again now and then.
    private func refresh() {
        let index = LibraryIndexRepository.shared.load()
        guard index.documents != entries || Date().timeIntervalSince(loadedAt) > 30 else { return }
        entries = index.documents
        notes = NoteLibrary.notes(in: index, fs: AppEnvironment.current.fs)
        loadedAt = Date()
    }

    func find(for passage: String, in session: ReaderSession, limit: Int = 2, done: @escaping ([RelatedNote]) -> Void) {
        let here = session.fingerprint
        let own = NoteLibrary.notes(session.notes, words: session.words, book: session.bookURL.deletingPathExtension().lastPathComponent, path: session.bookURL.path, fingerprint: here)
        queue.async { [self] in
            refresh()
            let found = RelatedNotes.find(for: passage, in: own + notes.filter { $0.fingerprint != here }, here: here, limit: limit)
            DispatchQueue.main.async { done(found) }
        }
    }
}
