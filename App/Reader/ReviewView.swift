import AppKit
import Foundation
import ReaderCore
import SwiftUI

final class ReviewStore: ObservableObject {
    struct SaveNotice {
        enum Kind { case retry, updated, sourceChanged }

        let message: String
        let kind: Kind
        var canRetry: Bool { kind == .retry }
    }

    @Published var dueItems: [DueReviewEntry] = []
    @Published var scheduledItems: [DueReviewEntry] = []
    @Published var clozeInput = ""
    @Published var recallInput = ""
    @Published var confidence: ReviewConfidence = .none
    @Published var revealed = false
    @Published var scenarioIndex = 0
    @Published var dynamicScenario: TransferScenario?
    @Published var scenarioPausedMessage: String?
    @Published var scenarioLoading = false
    @Published var recoveryCard: FSRSCard?
    @Published var recoveryEntry: DueReviewEntry?
    @Published var recoveryPrevious: FSRSCard?
    @Published var recoveryWrongTyped: String?
    @Published var receipt: String?
    @Published private(set) var saveNotice: SaveNotice?
    @Published var lockedLocal = false

    private var activeKey = ""
    private var scenarioTask: Task<Void, Never>?
    private var recoveryDraft: String?

    var currentEntry: DueReviewEntry? { dueItems.first }
    var needsNewAnswer: Bool { saveNotice?.kind == .sourceChanged }
    var answerDraft: String {
        recoveryDraft ?? (currentEntry?.isWord == true ? clozeInput : recallInput)
    }

    var canChangeSetting: Bool {
        !needsNewAnswer && !revealed && recoveryCard == nil && confidence == .none
            && recallInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func reload() {
        // A temporary read failure must not discard an answer on return from the book.
        guard !needsNewAnswer, saveNotice?.canRetry != true else { return }
        reload(keeping: recoveryEntry == nil ? currentEntry : nil)
    }

    func refreshAfterFailure() {
        let changed = needsNewAnswer
        let shouldReload = saveNotice?.canRetry == true
        saveNotice = nil
        if changed {
            clearRecovery()
            activeKey = ""
            reload(keeping: nil)
        } else if shouldReload {
            clearRecovery()
            reload()
        }
    }

    private func markSourceChanged(_ entry: DueReviewEntry) {
        cancelScenario()
        receipt = nil
        saveNotice = SaveNotice(message: entry.isWord ? "This lookup changed" : "This note changed", kind: .sourceChanged)
    }

    private func reload(keeping active: DueReviewEntry?) {
        let env = AppEnvironment.current
        let index = LibraryIndexRepository.shared.load()
        let now = env.clock.now().timeIntervalSince1970
        let all = LibraryLearningIndex.loadAllScheduledCards(index: index, fs: env.fs)
        var due = LibraryLearningIndex.dueItems(in: all, now: now)
        if let recoveryEntry, let recoveryCard,
           let latest = all.first(where: { $0.id == recoveryEntry.id && $0.card.matchesReview(recoveryCard) }),
           !recoveryEntry.matchesSource(note: latest.note, word: latest.word) {
            markSourceChanged(recoveryEntry)
            return
        }
        // Newly due cards can change the order while the reader is at the source.
        // Keep only the same review turn at the front until it has been graded.
        if let active, let position = due.firstIndex(where: {
            $0.id == active.id && $0.card.matchesReview(active.card)
        }) {
            let latest = due[position]
            if !active.matchesSource(note: latest.note, word: latest.word) {
                if revealed || !recallInput.isEmpty || !clozeInput.isEmpty || confidence != .none {
                    markSourceChanged(active)
                    return
                }
                activeKey = ""
            }
            if position != 0 {
                due.remove(at: position)
                due.insert(latest, at: 0)
            }
        }
        dueItems = due
        scheduledItems = all
        syncActiveItem()
    }

    private func syncActiveItem() {
        guard let item = currentEntry else {
            cancelScenario()
            activeKey = ""
            return
        }
        let key = "\(item.id)#\(item.card.turn)"
        if key != activeKey {
            cancelScenario()
            activeKey = key
            clozeInput = ""
            recallInput = ""
            confidence = .none
            revealed = false
            scenarioIndex = item.scenarios.isEmpty ? 0 : item.card.turn % item.scenarios.count
            dynamicScenario = item.scenarios.isEmpty ? nil : item.scenarios[scenarioIndex]
            scenarioPausedMessage = nil
            lockedLocal = false
        }
    }

    func checkCloze() {
        guard !needsNewAnswer, let item = currentEntry, let word = item.word else { return }
        let typed = clozeInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if typed.isEmpty || LearningTextAnalyzer.clozeMatches(typed: typed, expected: word.word) || item.card.retry {
            saveNotice = nil
            revealed = true
        } else {
            grade(item, grade: .forgot, wrongTyped: typed)
        }
    }

    func grade(_ item: DueReviewEntry, grade: FSRSGrade, wrongTyped: String? = nil) {
        guard recoveryCard == nil, currentEntry == item else { return }
        let now = AppEnvironment.current.clock.now().timeIntervalSince1970
        let prev = item.card
        let next = FSRSScheduler.schedule(prev, grade: grade, now: now, confidence: confidence)
        let action = revealed ? "“\(grade.label)”" : "this answer"
        let draft = wrongTyped ?? answerDraft
        guard persist(next, replacing: prev, for: item, action: action) else { return }
        if next.retry {
            recoveryEntry = item
            recoveryCard = next
            recoveryPrevious = prev
            recoveryWrongTyped = wrongTyped
            recoveryDraft = draft
            receipt = nil
        } else {
            clearRecovery()
            receipt = "\(item.bookTitle) · \(grade.label) · Returns \(Self.shortDate(next.dueAt))"
        }
        activeKey = ""
        reload(keeping: nil)
    }

    private func clearRecovery() {
        recoveryEntry = nil
        recoveryCard = nil
        recoveryPrevious = nil
        recoveryWrongTyped = nil
        recoveryDraft = nil
    }

    func continueFromRecovery() {
        clearRecovery()
        saveNotice = nil
        reload(keeping: nil)
    }

    func deferRecoveryToTomorrow() {
        guard let item = recoveryEntry, let card = recoveryCard else { return }
        let now = AppEnvironment.current.clock.now().timeIntervalSince1970
        let deferred = FSRSScheduler.deferToTomorrow(card, now: now)
        guard persist(deferred, replacing: card, for: item, action: "the new date") else { return }
        continueFromRecovery()
    }

    func overrideSameMeaning() {
        guard let item = recoveryEntry, let previous = recoveryPrevious, let card = recoveryCard else { return }
        let typed = recoveryWrongTyped ?? ""
        guard persist(previous, replacing: card, for: item, action: "the correction") else { return }
        clearRecovery()
        reload(keeping: item)
        guard let restored = currentEntry, restored.id == item.id,
              restored.card.matchesReview(previous) else { return }
        clozeInput = typed
        revealed = true
    }

    private func cancelScenario() {
        scenarioTask?.cancel()
        scenarioTask = nil
        scenarioLoading = false
    }

    func requestAnotherSetting() {
        guard canChangeSetting, !scenarioLoading, let item = currentEntry, let note = item.note else { return }
        if item.scenarios.count > 1 {
            scenarioIndex = (scenarioIndex + 1) % item.scenarios.count
            dynamicScenario = item.scenarios[scenarioIndex]
            scenarioPausedMessage = nil
            lockedLocal = false
            return
        }
        let env = AppEnvironment.current
        let settings = ReaderSession.withResolvedCLIs(env.settings.load())
        let provider = ReaderSession.resolveUsableProvider(requested: settings.defaultProvider, settings: settings)
        guard ReaderSession.isProviderUsable(provider, settings: settings) else {
            scenarioPausedMessage = "AI scenarios paused. Using your saved question."
            lockedLocal = true
            return
        }
        scenarioLoading = true
        scenarioPausedMessage = nil
        let previousPrompts = item.scenarios.map(\.prompt)
        let bookText = BookTextCache.load(caches: env.paths.caches, fingerprint: item.bookFingerprint, fs: env.fs)
            ?? BookText(title: item.bookTitle, pages: [BookPage(marker: "p. \(note.page ?? 1)", text: note.quote, page: note.page)])
        scenarioTask = Task.detached(priority: .userInitiated) { [weak self] in
            let router = AIRouter(
                settings: settings,
                openAIKey: ReaderSession.apiKey(for: .openai, chosen: provider),
                anthropicKey: ReaderSession.apiKey(for: .anthropic, chosen: provider),
                transport: env.http,
                runner: env.makeCommandRunner()
            )
            let runner = LearningAIRunner(router: router)
            let dir = Paths.join(NSTemporaryDirectory(), "reader-transfer-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(atPath: dir) }
            let scenario = try? await runner.generateTransferScenario(
                book: bookText,
                note: note,
                previousPrompts: previousPrompts,
                provider: provider,
                cliDirectory: dir,
                originalBookPath: item.bookPath,
                fs: env.fs
            )
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.scenarioLoading = false
                // A late reply or failure must leave an answer in progress paired with its question.
                guard self.canChangeSetting, self.currentEntry?.id == item.id,
                      self.currentEntry?.card.turn == item.card.turn else { return }
                self.lockedLocal = scenario == nil
                if let scenario {
                    self.dynamicScenario = scenario
                } else {
                    self.scenarioPausedMessage = "New scenarios paused. Using your saved question."
                }
            }
        }
    }

    func openSource(for item: DueReviewEntry) {
        let lookup = item.word.flatMap { WordReviewCue($0).lookup }
        let position = ReadingPosition(
            page: item.note?.page ?? lookup?.page, cfi: item.note?.cfi ?? lookup?.cfi,
            section: item.note?.section ?? lookup?.section, quote: item.note?.quote ?? lookup?.quote,
            prefix: item.note?.prefix ?? lookup?.prefix, suffix: item.note?.suffix ?? lookup?.suffix
        )
        let url = URL(fileURLWithPath: item.bookPath)
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, _ in
            guard let readerDoc = document as? ReaderDocument, let session = readerDoc.session else { return }
            session.learning.jumpToEvidence(
                position,
                kind: .review,
                label: "Back to review",
                onReturn: {
                    (NSApp.delegate as? AppDelegate)?.showReview(nil)
                }
            )
        }
    }

    private func persist(
        _ card: FSRSCard, replacing previous: FSRSCard, for item: DueReviewEntry, action: String
    ) -> Bool {
        guard !needsNewAnswer else { return false }
        receipt = nil
        saveNotice = nil
        do {
            let index = LibraryIndexRepository.shared.load()
            guard let book = index.documents.first(where: { $0.fingerprint == item.bookFingerprint }) else {
                throw LearningStore.ReviewError.missingSource
            }
            let openSessions = NSDocumentController.shared.documents
                .compactMap { ($0 as? ReaderDocument)?.session }
            if let open = openSessions.first(where: { $0.fingerprint == item.bookFingerprint }) {
                let latest = try LibraryLearningIndex.validatedSource(item, in: book, fs: AppEnvironment.current.fs)
                try open.learning.applyReviewedCard(card, replacing: previous, source: latest)
            } else {
                try LibraryLearningIndex.saveCardUpdate(
                    card, replacing: previous, source: item, bookEntry: book, fs: AppEnvironment.current.fs
                )
                NotificationCenter.default.post(name: .readerLearningDidChange, object: nil)
            }
            return true
        } catch LearningStore.ReviewError.sourceChanged {
            markSourceChanged(item)
        } catch LearningStore.ReviewError.changed {
            clearRecovery()
            activeKey = ""
            reload(keeping: nil)
            saveNotice = SaveNotice(message: "Review updated elsewhere. The latest schedule is shown.", kind: .updated)
        } catch {
            let detail: String
            switch error {
            case is DecodingError: detail = "This book’s review history is unreadable."
            case LearningStore.ReviewError.missingSource: detail = "The original item is unavailable."
            default: detail = "Check access to the book folder and try again."
            }
            saveNotice = SaveNotice(message: "Couldn’t save \(action). \(detail)", kind: .retry)
        }
        return false
    }

    static func shortDate(_ timestamp: TimeInterval) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d"
        return formatter.string(from: Date(timeIntervalSince1970: timestamp))
    }
}

struct ReviewView: View {
    @ObservedObject var store: ReviewStore
    var onClose: () -> Void
    @FocusState private var enteringWord: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let notice = store.saveNotice, notice.kind == .sourceChanged,
               let entry = store.recoveryEntry ?? store.currentEntry {
                let draft = store.answerDraft
                header(entry, cue: entry.word.map(WordReviewCue.init))
                ReviewPage {
                    Text(notice.message)
                        .font(.system(size: 24, weight: .semibold, design: .serif))
                        .accessibilityAddTraits(.isHeader)
                    Text("Your review schedule is unchanged. Reload to see the latest version.")
                        .foregroundStyle(Paper.secondary)
                    if !draft.isEmpty { answer("Your answer", text: draft) }
                }
                footer {
                    HStack(spacing: 14) {
                        Button("Reload review") { store.refreshAfterFailure() }
                            .buttonStyle(HelpPrimaryButtonStyle())
                        if !draft.isEmpty {
                            Text("Copy your answer first if you want to keep it.")
                                .font(.system(size: 13))
                                .foregroundStyle(Paper.secondary)
                        }
                    }
                }
            } else if let card = store.recoveryCard, let entry = store.recoveryEntry {
                let cue = entry.word.map(WordReviewCue.init)
                header(entry, cue: cue)
                ReviewPage { recovery(entry, card: card, cue: cue) }
                footer { recoveryActions }
            } else if let entry = store.currentEntry {
                let cue = entry.word.map(WordReviewCue.init)
                header(entry, cue: cue)
                ReviewPage(focusOnOpen: store.revealed || cue?.canRecall != true) {
                    if let receipt = store.receipt {
                        Text(receipt).font(AITheme.metaFont).foregroundStyle(Paper.secondary)
                    }
                    if entry.card.retry && !store.revealed {
                        Text("Back to this one")
                            .font(.system(size: 22, weight: .semibold, design: .serif))
                            .accessibilityAddTraits(.isHeader)
                    }
                    if let word = entry.word, let cue {
                        wordBody(word, cue: cue, retry: entry.card.retry)
                    } else if let note = entry.note {
                        noteBody(note)
                    }
                    memoryDisclosure(entry.card)
                }
                // Each new prompt or reveal begins at the top, even after reading a long answer.
                .id("\(entry.id)/\(entry.card.turn)/\(store.revealed)")
                footer {
                    if store.revealed {
                        gradeRow(entry)
                    } else {
                        attemptActions(entry, cue: cue)
                    }
                }
            } else {
                finishedView
            }
        }
        .font(.system(size: 14))
        .foregroundStyle(Paper.ink)
        .frame(maxWidth: 800, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity)
        .background(Paper.sheet)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.reviewWindow)
        .onAppear { store.reload() }
        .onReceive(NotificationCenter.default.publisher(for: .readerLearningDidChange)) { _ in
            store.reload()
        }
    }

    private func header(_ entry: DueReviewEntry, cue: WordReviewCue?) -> some View {
        HStack(spacing: 12) {
            Text("\(store.dueItems.count) due").font(.system(size: 13, weight: .semibold))
            Text("\(entry.bookTitle) · \(entry.isWord ? "Word" : "Note")")
                .font(.system(size: 13))
                .lineLimit(1)
                .foregroundStyle(Paper.secondary)
                .help(entry.bookTitle)
            Spacer(minLength: 0)
            Button { store.openSource(for: entry) } label: {
                HStack(spacing: 4) {
                    Text(entry.isWord && cue?.lookup == nil ? "Open book" : "View source line")
                    Image(systemName: "arrow.up.right").font(.system(size: 12)).accessibilityHidden(true)
                }
            }
            Button("Finish later", action: onClose)
        }
        .buttonStyle(HelpQuietButtonStyle())
        .padding(.leading, 28).padding(.trailing, 18).padding(.vertical, 10)
        .overlay(alignment: .bottom) { Paper.line.frame(height: 1) }
    }

    private func noticeLine(_ notice: ReviewStore.SaveNotice) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: notice.canRetry ? "exclamationmark.triangle" : "arrow.clockwise")
                .accessibilityHidden(true)
            Text(notice.message)
                .font(.system(size: 13, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 2)
            Button(notice.canRetry ? "Reload list" : "Dismiss") { store.refreshAfterFailure() }
                .buttonStyle(HelpQuietButtonStyle())
                .fixedSize()
                .help(notice.canRetry ? "Reload from disk without saving this answer" : "Dismiss this message")
                .accessibilityHint(notice.canRetry ? "Reloads the list without saving this answer." : "")
        }
    }

    private func footer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let notice = store.saveNotice, !store.needsNewAnswer {
                noticeLine(notice)
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 28).padding(.vertical, 16)
        .overlay(alignment: .top) { Paper.line.frame(height: 1) }
    }

    @ViewBuilder
    private func wordAnswer(_ word: WordEntry, cue: WordReviewCue) -> some View {
        Text(word.word)
            .font(.system(size: 24, weight: .semibold, design: .serif))
            .accessibilityAddTraits(.isHeader)
        if cue.prompt != nil {
            Text(cue.answer).font(Paper.serif(19)).lineSpacing(5)
        }
        if !cue.meaning.isEmpty {
            answer("Your lookup", text: cue.meaning)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: HelpInk.ownLine)))
        }
    }

    @ViewBuilder
    private func wordBody(_ word: WordEntry, cue: WordReviewCue, retry: Bool) -> some View {
        if store.revealed {
            wordAnswer(word, cue: cue)
            let typed = store.clozeInput.trimmingCharacters(in: .whitespacesAndNewlines)
            if !typed.isEmpty, typed.lowercased() != word.word.lowercased() {
                Text("You answered “\(typed)”.").foregroundStyle(Paper.secondary)
            }
        } else if cue.canRecall {
            if !retry {
                Text(cue.prompt == nil ? "Which word goes with this meaning?" : "A word in context")
                    .font(.system(size: 22, weight: .semibold, design: .serif))
                    .accessibilityAddTraits(.isHeader)
            }
            if let clue = cue.prompt ?? cue.hint {
                Text(clue).font(Paper.serif(19)).lineSpacing(5)
                    .accessibilityLabel(Text(clue.replacingOccurrences(of: "________", with: "blank")))
            }
            let hint = cue.prompt == nil ? "Type the word" : "Type the missing word"
            TextField(hint, text: $store.clozeInput, prompt: Text(hint).foregroundColor(Paper.secondary))
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .frame(maxWidth: 320)
                .onSubmit { store.checkCloze() }
                .focused($enteringWord)
                .task {
                    await Task.yield()
                    if !Task.isCancelled { enteringWord = true }
                }
                .accessibilityIdentifier(AccessibilityID.reviewClozeInput)
            if cue.prompt != nil, let meaning = cue.hint {
                Text("Your meaning: \(meaning)").foregroundStyle(Paper.secondary)
                    .accessibilityLabel(Text("Your meaning: \(meaning.replacingOccurrences(of: "________", with: "blank"))"))
            }
        } else {
            Text("This word has no saved sentence or meaning to use as a clue.")
        }
    }

    @ViewBuilder
    private func noteBody(_ note: NoteEntry) -> some View {
        let scenario = store.lockedLocal ? nil : store.dynamicScenario
        let question = (scenario?.prompt ?? note.extras["question"]?.string ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let quote = note.quote.trimmingCharacters(in: .whitespacesAndNewlines)
        if !question.isEmpty {
            Text(question).font(.system(size: 18, weight: .medium)).lineSpacing(4)
                .accessibilityAddTraits(.isHeader)
        } else if !quote.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("What did you write about this line?")
                    .font(.system(size: 19, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("“\(quote)”").font(Paper.serif(19)).lineSpacing(5)
            }
        } else {
            Text("What do you remember about this note?")
                .font(.system(size: 19, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
        }
        if let paused = store.scenarioPausedMessage {
            Text(paused).font(AITheme.metaFont).foregroundStyle(AITheme.statusWarn)
        }
        if store.revealed {
            if store.recallInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                answer("Your original note", text: note.body, original: true)
            } else {
                HStack(alignment: .top, spacing: 14) {
                    answer("You recalled", text: store.recallInput)
                    answer("Your original note", text: note.body, original: true)
                }
            }
            if let guidance = scenario?.guidance {
                Text(guidance).font(AITheme.metaFont).foregroundStyle(Paper.secondary)
            }
            if store.confidence != .none {
                Text("You chose “\(store.confidence.rawValue)” before looking.")
                    .font(.system(size: 12))
                    .foregroundStyle(Paper.secondary)
            }
        } else {
            LearningTextView(
                text: $store.recallInput,
                placeholder: "Think it through or write a few words…",
                accessibilityID: AccessibilityID.reviewRecallInput,
                accessibilityLabel: "Your recall"
            )
            .containerRelativeFrame(.vertical) { height, _ in
                min(170, max(96, height * 0.36))
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Paper.secondary, lineWidth: 1))
            HStack(spacing: 8) {
                Text("How sure?").foregroundStyle(Paper.secondary)
                ForEach(ReviewConfidence.selectableCases) { level in
                    let selected = store.confidence == level
                    Button {
                        store.confidence = selected ? .none : level
                    } label: {
                        Text(level.rawValue)
                            .foregroundStyle(selected ? Paper.sheet : Paper.ink)
                            .padding(.horizontal, 14).frame(height: 30)
                            .background(selected ? Paper.ink : Paper.subtle, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
                Spacer()
                if store.canChangeSetting {
                    Button(store.scenarioLoading ? "Loading…" : "Another setting") {
                        store.requestAnotherSetting()
                    }
                    .buttonStyle(HelpQuietButtonStyle())
                    .disabled(store.scenarioLoading)
                }
            }
            .frame(height: 32)
        }
    }

    private func answer(_ title: String, text: String, original: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(original ? Color(nsColor: HelpInk.ownMuted) : Paper.secondary)
            Text(text).font(Paper.serif(16)).lineSpacing(4).textSelection(.enabled)
        }
        .foregroundStyle(original ? Color(nsColor: HelpInk.ownText) : Paper.ink)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(original ? Color(nsColor: HelpInk.ownFill) : Paper.canvas, in: RoundedRectangle(cornerRadius: 10))
    }

    private func attemptActions(_ entry: DueReviewEntry, cue: WordReviewCue?) -> some View {
        HStack(spacing: 12) {
            if let cue, !cue.canRecall {
                Button("Show word") { store.revealed = true }
                    .buttonStyle(HelpPrimaryButtonStyle())
                    .accessibilityIdentifier(AccessibilityID.reviewRevealButton)
            } else if entry.isWord {
                Button("Check the word") { store.checkCloze() }
                    .buttonStyle(HelpPrimaryButtonStyle())
                Button("I don't remember") { store.grade(entry, grade: .forgot) }
                    .buttonStyle(HelpQuietButtonStyle())
            } else {
                Button("Reveal note") { store.revealed = true }
                    .buttonStyle(HelpPrimaryButtonStyle())
                    .accessibilityIdentifier(AccessibilityID.reviewRevealButton)
                Button("Forgot") { store.grade(entry, grade: .forgot) }
                    .buttonStyle(HelpQuietButtonStyle())
            }
        }
    }

    private func gradeRow(_ entry: DueReviewEntry) -> some View {
        let now = AppEnvironment.current.clock.now().timeIntervalSince1970
        return VStack(alignment: .leading, spacing: 8) {
            if store.saveNotice == nil {
                Text("How did recall feel?").font(.system(size: 13, weight: .semibold))
            }
            HStack(spacing: 8) {
                ForEach(FSRSGrade.allCases) { grade in
                    let preview = FSRSScheduler.schedule(entry.card, grade: grade, now: now, confidence: store.confidence)
                    Button {
                        store.grade(entry, grade: grade)
                    } label: {
                        VStack(spacing: 3) {
                            Text(grade.label).font(.system(size: 14, weight: .medium))
                            Text(FSRSScheduler.intervalLabel(for: preview))
                                .font(.system(size: 12))
                                .foregroundStyle(Paper.ink)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .accessibilityIdentifier(gradeID(grade))
                }
            }
        }
    }

    private func recovery(_ entry: DueReviewEntry, card: FSRSCard, cue: WordReviewCue?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(store.recoveryWrongTyped != nil ? "The book used a different word" : "A shorter interval")
                .font(.system(size: 24, weight: .semibold, design: .serif))
            Text("You’ll see this once more at the end of this session.")
            if let typed = store.recoveryWrongTyped, !typed.isEmpty {
                answer("You answered", text: typed)
            }
            if let note = entry.note {
                answer("Your original note", text: note.body, original: true)
                if !note.quote.isEmpty { Text("“\(note.quote)”").font(Paper.serif(17)) }
            } else if let word = entry.word, let cue {
                wordAnswer(word, cue: cue)
            }
            if let previous = store.recoveryPrevious {
                Text(String(format: "Stability adjusted from %.2f to %.2f days.", previous.stability, card.stability))
                    .font(AITheme.metaFont)
                    .foregroundStyle(Paper.secondary)
            }
            memoryDisclosure(card)
        }
    }

    private var recoveryActions: some View {
        let retry = store.saveNotice == nil ? "Try again" : "Review again"
        return HStack(spacing: 8) {
            Button(store.dueItems.count > 1 ? "Continue" : retry) { store.continueFromRecovery() }
                .buttonStyle(HelpPrimaryButtonStyle())
            Button("Leave for tomorrow") { store.deferRecoveryToTomorrow() }
                .buttonStyle(HelpQuietButtonStyle())
            if store.recoveryWrongTyped != nil {
                Button("I meant the same thing") { store.overrideSameMeaning() }
                    .buttonStyle(HelpQuietButtonStyle())
                    .accessibilityIdentifier(AccessibilityID.reviewOverrideSameButton)
            }
        }
    }

    private var finishedView: some View {
        VStack(alignment: .leading, spacing: 0) {
            ReviewPage {
                Text("Nothing else due today")
                    .font(.system(size: 24, weight: .semibold, design: .serif))
                ForEach(store.scheduledItems) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.word?.word ?? String((item.note?.body ?? "").prefix(64)))
                            .font(.system(size: 14, weight: .medium))
                        Text("\(item.bookTitle) · \(item.card.lastGrade?.label ?? "Scheduled") · Returns \(ReviewStore.shortDate(item.card.dueAt))")
                            .font(AITheme.metaFont)
                            .foregroundStyle(Paper.secondary)
                    }
                }
            }
            footer { Button("Close", action: onClose).buttonStyle(HelpPrimaryButtonStyle()) }
        }
    }

    private func memoryDisclosure(_ card: FSRSCard) -> some View {
        let now = AppEnvironment.current.clock.now().timeIntervalSince1970
        let r = FSRSScheduler.recallProbability(elapsedDays: FSRSScheduler.elapsedDays(for: card, now: now), stability: card.stability)
        return DisclosureGroup("Review timing · FSRS-6") {
            VStack(alignment: .leading, spacing: 4) {
                Text(String(format: "Stability: %.2f days", card.stability))
                Text(String(format: "Difficulty: %.2f / 10", card.difficulty))
                Text("Retrievability: \(Int((r * 100).rounded()))%")
                Text("Due: \(card.retry ? "End of session" : ReviewStore.shortDate(card.dueAt))")
            }
            .font(AITheme.metaFont)
            .foregroundStyle(AITheme.inkSecondary)
            .padding(.top, 4)
        }
        .font(AITheme.metaFont)
    }

    private func gradeID(_ grade: FSRSGrade) -> AccessibilityID {
        switch grade {
        case .forgot: return AccessibilityID.reviewGradeForgot
        case .hard: return AccessibilityID.reviewGradeHard
        case .good: return AccessibilityID.reviewGradeGood
        case .easy: return AccessibilityID.reviewGradeEasy
        }
    }
}

private struct ReviewPage<Content: View>: View {
    var focusOnOpen = true
    @ViewBuilder let content: Content

    var body: some View {
        StudyScrollView(focusOnOpen: focusOnOpen) {
            VStack(alignment: .leading, spacing: 14) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 28).padding(.vertical, 14)
        }
    }
}

/// Scroll a comparison independently of its actions. Page keys leave one line of context.
struct StudyScrollView<Content: View>: View {
    var focusOnOpen = true
    var inPopover = false
    @ViewBuilder let content: Content
    @State private var position = ScrollPosition(edge: .top)
    @State private var geometry: ScrollGeometry?
    @FocusState private var reading: Bool

    private var scrollable: Bool {
        guard let geometry else { return false }
        return geometry.contentSize.height > geometry.containerSize.height
    }

    var body: some View {
        ScrollView { content }
        .scrollBounceBehavior(.basedOnSize)
        .scrollPosition($position)
        .focusable(scrollable)
        .background {
            if inPopover && scrollable {
                PreviewPageKeys(move: move).allowsHitTesting(false)
            }
        }
        .focused($reading)
        .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { _, current in
            geometry = current
        }
        .task(id: scrollable) {
            guard scrollable, focusOnOpen, !inPopover else { return }
            await Task.yield()
            if !Task.isCancelled { reading = true }
        }
        .onKeyPress(keys: [.home, .end, .pageUp, .pageDown]) { press in
            reading && move(press.key) ? .handled : .ignored
        }
    }

    private func move(_ key: KeyEquivalent) -> Bool {
        guard let visible = geometry?.visibleRect else { return false }
        let page = max(1, visible.height - 22)
        switch key {
        case .home: position.scrollTo(edge: .top)
        case .end: position.scrollTo(edge: .bottom)
        case .pageDown: position.scrollTo(y: visible.minY + page)
        case .pageUp: position.scrollTo(y: max(0, visible.minY - page))
        default: return false
        }
        return true
    }
}

/// A transient popover otherwise leaves page keys with the underlying book
/// until a click in the text. Give only a scrollable preview a responder.
private struct PreviewPageKeys: NSViewRepresentable {
    let move: (KeyEquivalent) -> Bool

    final class Receiver: NSView {
        var move: ((KeyEquivalent) -> Bool)?
        override var acceptsFirstResponder: Bool { true }
        override var needsPanelToBecomeKey: Bool { true }

        override func keyDown(with event: NSEvent) {
            guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                  let c = event.charactersIgnoringModifiers?.first,
                  move?(KeyEquivalent(c)) == true else { return super.keyDown(with: event) }
        }
    }

    func makeNSView(context: Context) -> Receiver {
        let receiver = Receiver()
        DispatchQueue.main.async { [weak receiver] in
            guard let receiver, receiver.move != nil, let window = receiver.window, window.isVisible,
                  window.parent != nil, !(window.firstResponder is NSTextView) else { return }
            window.makeFirstResponder(receiver)
        }
        return receiver
    }

    func updateNSView(_ receiver: Receiver, context: Context) {
        receiver.move = move
    }

    static func dismantleNSView(_ receiver: Receiver, coordinator: ()) {
        receiver.move = nil
    }
}
