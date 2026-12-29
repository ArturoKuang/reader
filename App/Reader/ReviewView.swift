import AppKit
import Foundation
import ReaderCore
import SwiftUI

final class ReviewStore: ObservableObject {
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
    @Published var lockedLocal = false

    private var activeKey = ""
    private var scenarioTask: Task<Void, Never>?

    var currentEntry: DueReviewEntry? { dueItems.first }

    func reload() {
        let env = AppEnvironment.current
        let index = LibraryIndexRepository.shared.load()
        let now = env.clock.now().timeIntervalSince1970
        let due = LibraryLearningIndex.loadAllDueItems(index: index, now: now, fs: env.fs)
        let all = LibraryLearningIndex.loadAllScheduledCards(index: index, fs: env.fs)
        dueItems = due
        scheduledItems = all
        syncActiveItem()
    }

    private func syncActiveItem() {
        guard let item = currentEntry else {
            activeKey = ""
            return
        }
        let key = "\(item.id)#\(item.card.turn)"
        if key != activeKey {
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
        guard let item = currentEntry, let word = item.word else { return }
        let typed = clozeInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if typed.isEmpty {
            revealed = true
            return
        }
        if LearningTextAnalyzer.clozeMatches(typed: typed, expected: word.word) || item.card.retry {
            revealed = true
        } else {
            grade(item, grade: .forgot, wrongTyped: typed)
        }
    }

    func grade(_ item: DueReviewEntry, grade: FSRSGrade, wrongTyped: String? = nil) {
        let now = AppEnvironment.current.clock.now().timeIntervalSince1970
        let prev = item.card
        let next = FSRSScheduler.schedule(prev, grade: grade, now: now, confidence: confidence)
        persist(card: next, for: item)
        if next.retry {
            recoveryEntry = item
            recoveryCard = next
            recoveryPrevious = prev
            recoveryWrongTyped = wrongTyped
            receipt = nil
        } else {
            recoveryEntry = nil
            recoveryCard = nil
            recoveryPrevious = nil
            recoveryWrongTyped = nil
            receipt = "\(item.bookTitle) · \(grade.label) · Returns \(Self.shortDate(next.dueAt))"
        }
        activeKey = ""
        reload()
    }

    func continueFromRecovery() {
        recoveryEntry = nil
        recoveryCard = nil
        recoveryPrevious = nil
        recoveryWrongTyped = nil
        reload()
    }

    func deferRecoveryToTomorrow() {
        guard let item = recoveryEntry, let card = recoveryCard else { return }
        let now = AppEnvironment.current.clock.now().timeIntervalSince1970
        let deferred = FSRSScheduler.deferToTomorrow(card, now: now)
        persist(card: deferred, for: item)
        continueFromRecovery()
    }

    func overrideSameMeaning() {
        guard let item = recoveryEntry, let previous = recoveryPrevious else { return }
        let typed = recoveryWrongTyped ?? ""
        persist(card: previous, for: item)
        recoveryEntry = nil
        recoveryCard = nil
        recoveryPrevious = nil
        recoveryWrongTyped = nil
        reload()
        activeKey = "\(item.id)#\(previous.turn)"
        clozeInput = typed
        revealed = true
    }

    func requestAnotherSetting() {
        guard let item = currentEntry, let note = item.note else { return }
        guard recallInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if item.scenarios.count > 1 {
            scenarioIndex = (scenarioIndex + 1) % item.scenarios.count
            dynamicScenario = item.scenarios[scenarioIndex]
            scenarioPausedMessage = nil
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
        scenarioTask?.cancel()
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
            do {
                let scenario = try await runner.generateTransferScenario(
                    book: bookText,
                    note: note,
                    previousPrompts: previousPrompts,
                    provider: provider,
                    cliDirectory: dir,
                    originalBookPath: item.bookPath,
                    fs: env.fs
                )
                await MainActor.run {
                    self?.dynamicScenario = scenario
                    self?.scenarioLoading = false
                }
            } catch {
                await MainActor.run {
                    self?.scenarioPausedMessage = "New scenarios paused. Using your saved question."
                    self?.lockedLocal = true
                    self?.scenarioLoading = false
                }
            }
        }
    }

    func openSource(for item: DueReviewEntry) {
        let quote = item.note?.quote ?? item.word?.lookups.first?.quote ?? item.word?.word
        let page = item.note?.page ?? item.word?.lookups.first?.page
        let cfi = item.note?.cfi ?? item.word?.lookups.first?.cfi
        let position = ReadingPosition(page: page, cfi: cfi, section: nil, quote: quote)
        let url = URL(fileURLWithPath: item.bookPath)
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, _ in
            guard let readerDoc = document as? ReaderDocument, let session = readerDoc.session else { return }
            session.learning.jumpToEvidence(
                quote: quote ?? "",
                page: page,
                kind: .review,
                label: "Back to review",
                onReturn: {
                    (NSApp.delegate as? AppDelegate)?.showReview(nil)
                }
            )
            if let wc = ReaderWindowController.controller(for: session) {
                wc.reveal(position)
            }
        }
    }

    private func persist(card: FSRSCard, for item: DueReviewEntry) {
        let openSessions = NSDocumentController.shared.documents
            .compactMap { ($0 as? ReaderDocument)?.session }
        if let open = openSessions.first(where: { $0.fingerprint == item.bookFingerprint }) {
            open.learning.applyReviewedCard(card)
            return
        }
        let env = AppEnvironment.current
        let index = LibraryIndexRepository.shared.load()
        if let bookEntry = index.documents.first(where: { $0.fingerprint == item.bookFingerprint }) {
            try? LibraryLearningIndex.saveCardUpdate(card, bookEntry: bookEntry, fs: env.fs)
            NotificationCenter.default.post(name: .readerLearningDidChange, object: nil)
        }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let recovery = store.recoveryCard, let entry = store.recoveryEntry {
                recoveryView(entry: entry, card: recovery)
            } else if let entry = store.currentEntry {
                activeReviewSpread(entry)
            } else {
                finishedView
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.reviewWindow)
        .onAppear { store.reload() }
        .onReceive(NotificationCenter.default.publisher(for: .readerLearningDidChange)) { _ in
            store.reload()
        }
    }

    private func activeReviewSpread(_ entry: DueReviewEntry) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("\(store.dueItems.count) due")
                    .font(AITheme.metaFont)
                    .foregroundStyle(AITheme.inkSecondary)
                Spacer()
                Button("Finish later", action: onClose)
                    .buttonStyle(.borderless)
                    .font(AITheme.metaFont)
            }
            HStack(alignment: .top, spacing: 28) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("\(entry.bookTitle)\(entry.isWord ? " · Word" : " · Note")")
                        .font(AITheme.metaFont)
                        .foregroundStyle(AITheme.inkSecondary)
                    Text(entry.card.retry ? "Back to this one" : (entry.isWord ? "A word in context" : "From your notes"))
                        .font(.system(size: 22, weight: .semibold, design: .serif))
                    if entry.isWord, let word = entry.word {
                        wordBody(entry: entry, word: word)
                    } else if let note = entry.note {
                        noteBody(entry: entry, note: note)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 12) {
                    Button("View source line ↗") { store.openSource(for: entry) }
                        .buttonStyle(.borderless)
                        .font(AITheme.metaFont)
                    memoryDisclosure(entry.card)
                }
                .frame(width: 190, alignment: .leading)
            }
            if let receipt = store.receipt {
                Text(receipt)
                    .font(AITheme.metaFont)
                    .foregroundStyle(AITheme.inkSecondary)
            }
        }
    }

    @ViewBuilder
    private func wordBody(entry: DueReviewEntry, word: WordEntry) -> some View {
        let sentence = word.lookups.first?.sentence ?? word.word
        let cloze = LearningTextAnalyzer.clozeSentence(word: word.word, sentence: sentence)
        if store.revealed {
            Text(sentence).font(AITheme.proseFont)
            if !store.clozeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               store.clozeInput.lowercased() != word.word.lowercased() {
                Text("“\(store.clozeInput)” fits the sense. The book's word is “\(word.word).”")
                    .font(AITheme.metaFont)
                    .foregroundStyle(AITheme.inkSecondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("YOUR LOOKUP").font(.system(size: 10, weight: .semibold)).foregroundStyle(AITheme.inkSecondary)
                Text(WordStore.effectiveDefinition(for: word)).font(AITheme.proseFont)
            }
            gradeRow(entry)
        } else {
            if let cloze {
                Text("\(cloze.before)________\(cloze.after)").font(AITheme.proseFont)
            } else {
                Text(sentence).font(AITheme.proseFont)
            }
            TextField("Type the missing word", text: $store.clozeInput)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 260)
                .onSubmit { store.checkCloze() }
                .accessibilityIdentifier(AccessibilityID.reviewClozeInput)
            Text("Your meaning: \(WordStore.effectiveDefinition(for: word))")
                .font(AITheme.metaFont)
                .foregroundStyle(AITheme.inkSecondary)
            HStack(spacing: 10) {
                Button("Check the word") { store.checkCloze() }
                    .buttonStyle(.borderedProminent)
                Button("I don't remember") { store.grade(entry, grade: .forgot) }
            }
        }
    }

    @ViewBuilder
    private func noteBody(entry: DueReviewEntry, note: NoteEntry) -> some View {
        let prompt = (!store.lockedLocal ? store.dynamicScenario?.prompt : nil)
            ?? note.extras["question"]?.string
            ?? "What did you write about this line?"
        Text(prompt).font(AITheme.proseFont)
        if let paused = store.scenarioPausedMessage {
            Text(paused).font(AITheme.metaFont).foregroundStyle(AITheme.statusWarn)
        }
        if store.revealed {
            if !store.recallInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("YOU RECALLED").font(.system(size: 10, weight: .semibold)).foregroundStyle(AITheme.inkSecondary)
                    Text(store.recallInput).font(.system(size: 13))
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("YOUR ORIGINAL NOTE").font(.system(size: 10, weight: .semibold)).foregroundStyle(AITheme.inkSecondary)
                Text(note.body).font(AITheme.proseFont)
            }
            if let guidance = store.dynamicScenario?.guidance, !store.lockedLocal {
                Text(guidance).font(AITheme.metaFont).foregroundStyle(AITheme.inkSecondary)
            }
            if store.confidence != .none {
                Text("You chose “\(store.confidence.rawValue)” before looking.")
                    .font(AITheme.metaFont)
                    .foregroundStyle(AITheme.inkSecondary)
            }
            gradeRow(entry)
        } else {
            if store.recallInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && store.confidence == .none {
                Button(store.scenarioLoading ? "Loading…" : "Another setting") {
                    store.requestAnotherSetting()
                }
                .buttonStyle(.borderless)
                .font(AITheme.metaFont)
                .disabled(store.scenarioLoading)
            }
            LearningTextView(
                text: $store.recallInput,
                placeholder: "Think it through or write a few words…",
                accessibilityID: AccessibilityID.reviewRecallInput,
                accessibilityLabel: "Your recall"
            )
            .frame(minHeight: 88, maxHeight: 140)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(AITheme.hairline, lineWidth: 0.75))
            HStack(spacing: 8) {
                Text("How sure?").font(AITheme.metaFont).foregroundStyle(AITheme.inkSecondary)
                ForEach(ReviewConfidence.selectableCases) { level in
                    Button(level.rawValue) {
                        store.confidence = store.confidence == level ? .none : level
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .tint(store.confidence == level ? AITheme.ruleAccent : .secondary)
                }
            }
            HStack(spacing: 10) {
                Button("Reveal note") { store.revealed = true }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier(AccessibilityID.reviewRevealButton)
                Button("Forgot") { store.grade(entry, grade: .forgot) }
            }
        }
    }

    private func gradeRow(_ entry: DueReviewEntry) -> some View {
        let now = AppEnvironment.current.clock.now().timeIntervalSince1970
        return VStack(alignment: .leading, spacing: 8) {
            Text("How did recall feel?").font(.system(size: 13, weight: .semibold))
            HStack(spacing: 8) {
                ForEach(FSRSGrade.allCases) { grade in
                    let preview = FSRSScheduler.schedule(entry.card, grade: grade, now: now, confidence: store.confidence)
                    Button {
                        store.grade(entry, grade: grade)
                    } label: {
                        VStack(spacing: 2) {
                            Text(grade.label).font(.system(size: 12.5, weight: .medium))
                            Text(FSRSScheduler.intervalLabel(for: preview))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        .frame(minWidth: 82, minHeight: 38)
                    }
                    .accessibilityIdentifier(gradeID(grade))
                }
            }
        }
    }

    private func recoveryView(entry: DueReviewEntry, card: FSRSCard) -> some View {
        let prevS = store.recoveryPrevious?.stability
        return VStack(alignment: .leading, spacing: 14) {
            Text("Review · \(entry.bookTitle)")
                .font(AITheme.metaFont)
                .foregroundStyle(AITheme.inkSecondary)
            Text(store.recoveryWrongTyped != nil ? "Your answer and your note say different things" : "A shorter interval")
                .font(.system(size: 22, weight: .semibold, design: .serif))
            Text(prevS.map {
                String(format: "Stability adjusts from %.2f to %.2f days. This will come back once at the end of this session.", $0, card.stability)
            } ?? String(format: "Stability is now %.2f days. This will come back once at the end of this session.", card.stability))
                .font(AITheme.metaFont)
                .foregroundStyle(AITheme.inkSecondary)
            if let typed = store.recoveryWrongTyped, !typed.isEmpty {
                Text("You answered: \(typed)").font(.system(size: 13))
            }
            if let note = entry.note {
                Text(note.body).font(AITheme.proseFont)
                Text("“\(note.quote)”").font(AITheme.quoteFont).foregroundStyle(AITheme.inkSecondary)
            } else if let word = entry.word {
                Text(WordStore.effectiveDefinition(for: word)).font(AITheme.proseFont)
                if let sentence = word.lookups.first?.sentence {
                    Text("“\(sentence)”").font(AITheme.quoteFont).foregroundStyle(AITheme.inkSecondary)
                }
            }
            Button("View source line ↗") { store.openSource(for: entry) }
                .buttonStyle(.borderless)
                .font(AITheme.metaFont)
            HStack(spacing: 10) {
                Button(store.dueItems.count > 1 ? "Continue" : "Try again") { store.continueFromRecovery() }
                    .buttonStyle(.borderedProminent)
                Button("Leave for tomorrow") { store.deferRecoveryToTomorrow() }
                if store.recoveryWrongTyped != nil {
                    Button("I meant the same thing") { store.overrideSameMeaning() }
                        .accessibilityIdentifier(AccessibilityID.reviewOverrideSameButton)
                }
            }
            memoryDisclosure(card)
        }
    }

    private var finishedView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Review").font(AITheme.metaFont).foregroundStyle(AITheme.inkSecondary)
            Text("Nothing else due today")
                .font(.system(size: 24, weight: .semibold, design: .serif))
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(store.scheduledItems) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.word?.word ?? String((item.note?.body ?? "").prefix(64)))
                                .font(.system(size: 13, weight: .medium))
                            Text("\(item.card.lastGrade?.label ?? "Scheduled") · Returns \(ReviewStore.shortDate(item.card.dueAt))")
                                .font(AITheme.metaFont)
                                .foregroundStyle(AITheme.inkSecondary)
                        }
                    }
                }
            }
            Button("Close", action: onClose)
                .buttonStyle(.borderedProminent)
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
