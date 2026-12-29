import AppKit
import Foundation
import ReaderCore

extension Notification.Name {
    static let readerLearningDidChange = Notification.Name("ReaderLearningDidChange")
}

enum StudyMode: String, CaseIterable, Identifiable {
    case honestCheck
    case chapterWrap

    var id: String { rawValue }
    var label: String {
        switch self {
        case .honestCheck: return "Honest Check"
        case .chapterWrap: return "Chapter Wrap"
        }
    }
}

enum ReentryStep: Equatable {
    case offer
    case recall
    case shown
    case guess
}

enum HonestCheckPhase: Equatable {
    case idle
    case listingClaims
    case readingDraft
    case done(HonestCheckResult)
    case pausedOffline(String)

    var isBusy: Bool {
        if case .listingClaims = self { return true }
        if case .readingDraft = self { return true }
        return false
    }
}

enum WrapStep: Int, CaseIterable {
    case recall = 0
    case check = 1
    case localCompare = 2
    case connect = 3
}

enum WrapPhase: Equatable {
    case idle
    case listingClaims
    case readingRecall
    case done
    case pausedOffline(String)

    var isBusy: Bool {
        if case .listingClaims = self { return true }
        if case .readingRecall = self { return true }
        return false
    }
}

struct EvidenceReturnTarget: Identifiable {
    enum Kind {
        case honestCheck
        case chapterWrap
        case review
    }

    let id = UUID()
    let kind: Kind
    let label: String
    let onReturn: () -> Void
}

final class LearningController: ObservableObject {
    weak var session: ReaderSession?

    @Published var state: LearningState = .empty
    @Published var studyMode: StudyMode = .honestCheck

    // Moment 1: Re-entry
    @Published var reentryVisible = false {
        didSet {
            if reentryNote != nil, oldValue != reentryVisible { session?.publishAnnotationsChanged() }
        }
    }
    @Published var reentryStep: ReentryStep = .offer
    @Published var reentryNote: NoteEntry? {
        didSet {
            if reentryVisible, oldValue?.id != reentryNote?.id { session?.publishAnnotationsChanged() }
        }
    }
    @Published var reentryEchoes: [CrossBookNote] = []
    @Published var reentryCrossExpanded = false
    @Published var reentryRecallDraft = ""
    @Published var reentryGuessDraft = ""
    @Published var preReadQuestion = ""
    @Published var reentryPreReadOffline = false
    @Published var reentryPreReadLoading = false

    // Moment 2: Honest Check
    @Published var honestCheckFocus: SelectionContext?
    @Published var honestCheckNoteID: String?
    var honestCheckDraftID: String?
    @Published var honestCheckDraft = ""
    @Published var honestCheckQuestion = ""
    @Published var honestCheckPhase: HonestCheckPhase = .idle
    @Published var localCompareOpen = false
    @Published var checkedLocalClauses: Set<Int> = []
    @Published var honestCheckRestoredFromDraft = false
    @Published var honestCheckFocusToken = 0

    // Moment 3: Chapter Wrap
    @Published var wrapChapterKey = ""
    @Published var wrapChapterTitle = ""
    @Published var wrapStep: WrapStep = .recall
    @Published var wrapRecallDraft = ""
    @Published var wrapFocusToken = 0
    @Published var wrapPhase: WrapPhase = .idle
    @Published var wrapGaps: [ChapterWrapGap] = []
    @Published var wrapOmittedHighlights: [HighlightEntry] = []
    @Published var wrapLastCheckedDraft: String?
    @Published var wrapSavedNoteID: String?
    @Published var wrapSelectedChapterNoteID: String?
    @Published var wrapSelectedOtherNoteID: String?
    @Published var wrapSavedSynthesisID: String?
    @Published var crossBookNotes: [CrossBookNote] = []

    // Persistent evidence-jump return pill
    @Published var evidenceReturn: EvidenceReturnTarget?

    var checkTask: Task<Void, Never>?
    var wrapTask: Task<Void, Never>?
    var preReadTask: Task<Void, Never>?
    var checkRunner: CommandRunning?
    var wrapRunner: CommandRunning?
    var checkGeneration = 0
    var wrapGeneration = 0
    var loadedFromDisk = false
    var evaluatedOpen = false

    func attach(to session: ReaderSession) {
        self.session = session
        loadState()
    }

    func cancelAll() {
        cancelHonestCheck()
        wrapGeneration += 1
        wrapTask?.cancel()
        preReadTask?.cancel()
        wrapRunner?.cancel()
    }

    var statePath: String? {
        guard let session else { return nil }
        return LearningStore.filePath(
            directory: session.directory,
            usesVault: session.usesVault,
            bookFolder: session.bookFolder
        )
    }

    func loadState() {
        guard let session, let path = statePath else { return }
        let env = AppEnvironment.current
        var loaded = LearningStore.load(from: path, fs: env.fs)
        LearningStore.reconcile(&loaded, notes: session.notes, words: session.words)
        state = loaded
        reentryRecallDraft = loaded.reentry.recallDraft
        loadedFromDisk = true
        refreshCrossBookNotes()
    }

    func saveState() {
        guard let session, let path = statePath else { return }
        if !loadedFromDisk { loadState() }
        let env = AppEnvironment.current
        try? LearningStore.save(state, to: path, fs: env.fs)
        if !session.writesToVault {
            if LearningStore.applyExtras(from: state, to: &session.package) {
                session.markSidecarChanged()
            }
        }
        postLearningChanged()
    }

    func recordOpenAndEvaluateReentry() {
        guard let session, !evaluatedOpen else { return }
        evaluatedOpen = true
        if !loadedFromDisk { loadState() }
        let now = AppEnvironment.current.clock.now().timeIntervalSince1970
        let hasNotes = !session.notes.filter { !$0.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.isEmpty
        if AppEnvironment.current.showsFirstRunTips,
           state.reentry.shouldOfferReentry(now: now, hasNotes: hasNotes) {
            showReentryCue(force: false)
        }
        state.reentry.lastOpenedAt = now
        state.reentry.lastPage = session.page
        state.reentry.lastSection = session.sectionTitle
        saveState()
    }

    func recordClose() {
        guard let session else { return }
        let now = AppEnvironment.current.clock.now().timeIntervalSince1970
        state.reentry.lastClosedAt = now
        state.reentry.lastPage = session.page
        state.reentry.lastSection = session.sectionTitle
        saveState()
    }

    func refreshCrossBookNotes() {
        guard let session else { return }
        let index = LibraryIndexRepository.shared.load()
        crossBookNotes = LibraryLearningIndex.loadCrossBookNotes(
            excludingFingerprint: session.fingerprint,
            index: index,
            fs: AppEnvironment.current.fs
        )
    }

    // MARK: - Unfinished Drafts

    var unfinishedPassageDrafts: [UnfinishedDraft] {
        state.drafts.values
            .filter {
                $0.kind == .passage && !($0.body + $0.question).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    var currentDraftKey: String {
        if let draftID = honestCheckDraftID { return draftID }
        if let noteID = honestCheckNoteID { return "note:\(noteID)" }
        func key(_ value: String) -> String {
            "passage:\(SHA256.hex(Data(value.utf8)).prefix(16))"
        }
        guard let focus = honestCheckFocus else { return key("") }
        let location = focus.cfi ?? focus.page.map(String.init)
        let passage = (location.map { $0 + "\n" } ?? "") + focus.text
        // A page can contain the same line twice. Keep old quote and page keys
        // at their saved location, and let a new selection use its own context.
        let exact = key("\(passage)\n\(focus.prefix.utf8.count):\(focus.prefix)\(focus.suffix)")
        if state.drafts[exact] != nil { return exact }
        for older in [key(passage), key(focus.text)] {
            guard let prior = state.drafts[older], prior.cfi == focus.cfi,
                  prior.cfi != nil || prior.page == focus.page,
                  prior.prefix == nil || prior.prefix == focus.prefix,
                  prior.suffix == nil || prior.suffix == focus.suffix else { continue }
            return older
        }
        return exact
    }

    func stashHonestCheckDraft() {
        guard let session else { return }
        let key = currentDraftKey
        let trimmed = honestCheckDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let question = honestCheckQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        let original = honestCheckNoteID.flatMap { id in session.notes.first(where: { $0.id == id }) }
        let originalQuestion = original?.extras["question"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let unchanged = trimmed == original?.body.trimmingCharacters(in: .whitespacesAndNewlines) && question == originalQuestion
        if (trimmed.isEmpty && question.isEmpty) || unchanged {
            state.drafts.removeValue(forKey: key)
        } else {
            state.drafts[key] = UnfinishedDraft(
                id: key,
                kind: .passage,
                quote: honestCheckFocus?.text ?? "",
                question: honestCheckQuestion,
                body: honestCheckDraft,
                page: honestCheckFocus?.page ?? session.page,
                cfi: honestCheckFocus?.cfi,
                section: honestCheckFocus?.section ?? session.sectionTitle,
                prefix: honestCheckFocus?.prefix,
                suffix: honestCheckFocus?.suffix,
                noteID: honestCheckNoteID,
                updatedAt: AppEnvironment.current.clock.now().timeIntervalSince1970
            )
        }
        saveState()
    }

    func resumeUnfinishedDraft(_ draft: UnfinishedDraft) {
        let focus = SelectionContext(
            text: draft.quote,
            page: draft.page,
            cfi: draft.cfi,
            section: draft.section,
            prefix: draft.prefix ?? "",
            suffix: draft.suffix ?? "",
            sentence: draft.quote,
            rects: [],
            ttsStart: nil
        )
        openHonestCheck(focus: focus, noteID: draft.noteID, initialDraft: draft.body,
                        initialQuestion: draft.question, draftID: draft.id)
        honestCheckRestoredFromDraft = true
    }

    // MARK: - Moment 1: Re-entry

    /// Reserve the margin for the answer without showing it during recall.
    func concealsMarginNote(_ item: Annotation) -> Bool {
        guard reentryVisible, let reentryNote else { return false }
        return item.note?.id == reentryNote.id
    }

    var reentryHeading: String {
        let fallback = "Pick up where you left off"
        guard let closed = state.reentry.lastClosedAt else { return fallback }
        let elapsed = AppEnvironment.current.clock.now().timeIntervalSince1970 - closed
        guard elapsed.isFinite, elapsed >= 3_600 else { return fallback }
        if elapsed < FSRSScheduler.daySeconds {
            let hours = Int(elapsed / 3_600)
            return "Back after \(hours) \(hours == 1 ? "hour" : "hours")"
        }
        guard let days = Int(exactly: floor(elapsed / FSRSScheduler.daySeconds)) else { return fallback }
        return "Back after \(days) \(days == 1 ? "day" : "days")"
    }

    func showReentryCue(force: Bool = true) {
        guard let session else { return }
        cancelPreRead()
        refreshCrossBookNotes()
        let candidates = session.notes.filter {
            !$0.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.scope != "synthesis"
        }
        // A newly written note can be appended in memory, then reordered on disk.
        // Prefer the current page and use the edit time within that set.
        reentryNote = candidates.max { left, right in
            let here = left.page == session.page
            if here != (right.page == session.page) { return !here }
            return (left.updated ?? left.created ?? "") < (right.updated ?? right.created ?? "")
        }
        let contextText = [reentryNote?.quote, reentryNote?.body, session.sectionTitle]
            .compactMap { $0 }
            .joined(separator: " ")
        reentryEchoes = LearningTextAnalyzer.overlappingNotes(
            currentText: contextText,
            candidates: crossBookNotes,
            limit: 2
        )
        reentryStep = .offer
        reentryCrossExpanded = false
        reentryPreReadOffline = false
        reentryVisible = force || reentryNote != nil || !reentryEchoes.isEmpty
    }

    func dismissReentry() {
        cancelPreRead()
        reentryVisible = false
        reentryStep = .offer
        state.reentry.lastDismissedAt = AppEnvironment.current.clock.now().timeIntervalSince1970
        saveState()
    }

    func startReentryRecall() {
        guard let note = reentryNote else { return }
        // Older packages have just one unkeyed recall. Associate it with the
        // first note the reader resumes, without showing it on every page.
        if !state.reentry.recallDraft.isEmpty, !state.drafts.keys.contains(where: { $0.hasPrefix("reentry:") }) {
            updateReentryRecall(state.reentry.recallDraft)
        }
        reentryRecallDraft = state.drafts["reentry:\(note.id)"]?.body ?? ""
        reentryStep = .recall
    }

    func updateReentryRecall(_ text: String) {
        guard let note = reentryNote else { return }
        let key = "reentry:\(note.id)"
        if text.isEmpty {
            state.drafts.removeValue(forKey: key)
        } else {
            state.drafts[key] = UnfinishedDraft(
                id: key, kind: .review, quote: note.quote, body: text,
                page: note.page, cfi: note.cfi, section: note.section, noteID: note.id,
                updatedAt: AppEnvironment.current.clock.now().timeIntervalSince1970
            )
        }
        reentryRecallDraft = text
        state.reentry.recallDraft = text
        saveState()
    }

    func revealReentryNote() {
        reentryStep = .shown
    }

    func openReentryInMyWords() {
        guard let session else { return }
        let note = reentryNote
        let focus = note.map {
            SelectionContext(
                text: $0.quote,
                page: $0.page,
                cfi: $0.cfi,
                section: $0.section,
                prefix: $0.prefix,
                suffix: $0.suffix,
                sentence: $0.quote,
                rects: [],
                ttsStart: nil
            )
        } ?? session.selection
        let recalled = reentryRecallDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        reentryVisible = false
        openHonestCheck(focus: focus, noteID: note?.id, initialDraft: recalled.isEmpty ? nil : recalled)
    }

    private func cancelPreRead() {
        preReadTask?.cancel()
        preReadTask = nil
        reentryPreReadLoading = false
    }

    func startReentryGuess() {
        guard let session else { return }
        cancelPreRead()
        reentryStep = .guess
        reentryPreReadOffline = false
        // A dismissed draft still belongs to the question the reader saw.
        if !reentryGuessDraft.isEmpty, !preReadQuestion.isEmpty { return }
        let fallback = "Before reading further in \(session.sectionTitle.isEmpty ? "this section" : session.sectionTitle), what claim or mechanism do you expect next?"
        preReadQuestion = fallback
        guard let bookText = session.bookText else { return }
        let pageText = bookText.pages.first(where: { $0.page == session.page })?.text ?? bookText.pages.first?.text ?? ""
        guard !pageText.isEmpty else { return }
        let settings = ReaderSession.withResolvedCLIs(AppEnvironment.current.settings.load())
        let provider = ReaderSession.resolveUsableProvider(requested: session.effectiveAskProvider, settings: settings)
        guard ReaderSession.isProviderUsable(provider, settings: settings) else {
            reentryPreReadOffline = true
            return
        }
        reentryPreReadLoading = true
        let env = AppEnvironment.current
        let bookPath = session.bookURL.path
        let section = session.sectionTitle.isEmpty ? nil : session.sectionTitle
        preReadTask = Task.detached(priority: .userInitiated) { [weak self] in
            let router = AIRouter(
                settings: settings,
                openAIKey: ReaderSession.apiKey(for: .openai, chosen: provider),
                anthropicKey: ReaderSession.apiKey(for: .anthropic, chosen: provider),
                transport: env.http,
                runner: env.makeCommandRunner()
            )
            let runner = LearningAIRunner(router: router)
            let dir = Paths.join(NSTemporaryDirectory(), "reader-preread-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(atPath: dir) }
            do {
                let result = try await runner.generatePreReadQuestion(
                    book: bookText,
                    section: section,
                    excerpt: pageText,
                    provider: provider,
                    cliDirectory: dir,
                    originalBookPath: bookPath,
                    fs: env.fs
                )
                await MainActor.run {
                    guard !Task.isCancelled, let self else { return }
                    self.reentryPreReadLoading = false
                    if self.reentryGuessDraft.isEmpty { self.preReadQuestion = result.question }
                }
            } catch {
                await MainActor.run {
                    guard !Task.isCancelled, let self else { return }
                    self.reentryPreReadOffline = true
                    self.reentryPreReadLoading = false
                }
            }
        }
    }

    func commitTravelingGuess() {
        guard let session else { return }
        let text = reentryGuessDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        cancelPreRead()
        state.reentry.travelingGuess = TravelingGuess(
            id: IDs.make("g"),
            question: preReadQuestion,
            guess: text,
            page: session.page,
            section: session.sectionTitle.isEmpty ? nil : session.sectionTitle,
            quote: session.selection?.text,
            createdAt: AppEnvironment.current.clock.now().timeIntervalSince1970
        )
        reentryGuessDraft = ""
        reentryVisible = false
        reentryStep = .offer
        saveState()
        session.showToast("Holding your guess beside this section")
    }

    func dismissTravelingGuess() {
        state.reentry.travelingGuess = nil
        saveState()
    }

    func rewriteGuessAsNote() {
        guard let session, let guess = state.reentry.travelingGuess else { return }
        let focus = SelectionContext(
            text: guess.quote ?? (guess.section ?? "Page \(guess.page ?? session.page)"),
            page: guess.page ?? session.page,
            cfi: nil,
            section: guess.section ?? session.sectionTitle,
            prefix: "",
            suffix: "",
            sentence: guess.quote ?? "",
            rects: [],
            ttsStart: nil
        )
        openHonestCheck(focus: focus, initialDraft: guess.guess, initialQuestion: guess.question)
        // Transfer the guess into Unfinished in the same save. The reader may
        // close the book before typing anything else in the editor.
        state.reentry.travelingGuess = nil
        stashHonestCheckDraft()
    }

    // MARK: - Moment 4: Explicit FSRS-6 Opt-in

    func isInReview(id: String) -> Bool {
        state.cards[id] != nil
    }

    func reviewCard(id: String) -> FSRSCard? {
        state.cards[id]
    }

    func addToReview(noteID: String) {
        guard let session,
              let note = session.notes.first(where: { $0.id == noteID }),
              !note.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let now = AppEnvironment.current.clock.now().timeIntervalSince1970
        state.cards[noteID] = FSRSCard.initial(id: noteID, itemKind: .note, now: now)
        saveState()
        session.showToast("Added to review in 3 days")
    }

    func addToReview(wordID: String) {
        guard let session, session.words.contains(where: { $0.id == wordID }) else { return }
        let now = AppEnvironment.current.clock.now().timeIntervalSince1970
        state.cards[wordID] = FSRSCard.initial(id: wordID, itemKind: .word, now: now)
        saveState()
        session.showToast("Added to review in 3 days")
    }

    func removeFromReview(id: String) {
        guard let session else { return }
        state.cards.removeValue(forKey: id)
        saveState()
        session.showToast("Removed from review")
    }

    func applyReviewedCard(_ card: FSRSCard, replacing previous: FSRSCard, source: DueReviewEntry? = nil) throws {
        guard let session, let path = statePath else { throw LearningStore.ReviewError.missingSource }
        if let source, !session.writesToVault {
            guard source.card.id == card.id, source.bookFingerprint == session.fingerprint else {
                throw LearningStore.ReviewError.missingSource
            }
            try refreshReviewSource(source, in: session)
        }
        let mirrored = card.itemKind == .note
            ? session.notes.first { $0.id == card.id }?.extras["fsrs"]
            : session.words.first { $0.id == card.id }?.extras["fsrs"]
        try LearningStore.saveReview(
            card, replacing: previous, mirrored: mirrored, to: path, fs: AppEnvironment.current.fs
        )
        state.cards[card.id] = card
        if !session.writesToVault, LearningStore.applyExtras(from: state, to: &session.package, only: card.id) {
            session.markSidecarChanged()
        }
        postLearningChanged()
    }

    /// A grade changes an entry's metadata. Rebase that single clean entry on
    /// the validated disk version first, or the next save will see two edits
    /// and restore the old answer as a conflicting copy.
    private func refreshReviewSource(_ source: DueReviewEntry, in session: ReaderSession) throws {
        let id = source.card.id
        if !source.isWord { session.flushNoteBodies() }
        if let note = source.note {
            let local = session.notes.first { $0.id == id }
            let base = session.lastSyncedSidecarPackage.notes.notes.first { $0.id == id }
            guard local == base else {
                guard source.matchesSource(note: local, word: nil) else { throw LearningStore.ReviewError.sourceChanged }
                return
            }
            guard note != local else { return }
            replace(note, in: &session.package.notes.notes, id: \.id)
            replace(note, in: &session.lastSyncedSidecarPackage.notes.notes, id: \.id)
            session.revokeStaleNoteEdits()
        } else if let word = source.word {
            let local = session.words.first { $0.id == id }
            let base = session.lastSyncedSidecarPackage.words.words.first { $0.id == id }
            guard local == base else {
                guard source.matchesSource(note: nil, word: local) else { throw LearningStore.ReviewError.sourceChanged }
                return
            }
            guard word != local else { return }
            replace(word, in: &session.package.words.words, id: \.id)
            replace(word, in: &session.lastSyncedSidecarPackage.words.words, id: \.id)
        }
        session.annotationRevision += 1
        session.publishAnnotationsChanged()
    }

    private func replace<T>(_ entry: T, in entries: inout [T], id: KeyPath<T, String>) {
        if let i = entries.firstIndex(where: { $0[keyPath: id] == entry[keyPath: id] }) {
            entries[i] = entry
        } else {
            entries.append(entry)
        }
    }

    // MARK: - Evidence Return Pill

    func jumpToEvidence(_ position: ReadingPosition, kind: EvidenceReturnTarget.Kind, label: String, onReturn: @escaping () -> Void) {
        guard let session, let wc = ReaderWindowController.controller(for: session) else { return }
        evidenceReturn = EvidenceReturnTarget(kind: kind, label: label, onReturn: onReturn)
        wc.reveal(position)
    }

    func clearEvidenceReturn(kind: EvidenceReturnTarget.Kind? = nil) {
        if let kind, evidenceReturn?.kind != kind { return }
        evidenceReturn = nil
    }

    func triggerEvidenceReturn() {
        guard let target = evidenceReturn else { return }
        evidenceReturn = nil
        target.onReturn()
    }

    private func postLearningChanged() {
        if Thread.isMainThread {
            NotificationCenter.default.post(name: .readerLearningDidChange, object: nil)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .readerLearningDidChange, object: nil)
            }
        }
    }
}
