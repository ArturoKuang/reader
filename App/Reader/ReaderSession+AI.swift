import AppKit
import ReaderCore

extension ReaderSession {
    static func withResolvedCLIs(_ base: AISettings) -> AISettings {
        guard AppEnvironment.current.allowsCLIDiscovery else { return base }
        var copy = base
        copy.claudeCLIPath = CLILocator.resolvedPath(override: copy.claudeCLIPath, name: "claude")
        copy.codexCLIPath = CLILocator.resolvedPath(override: copy.codexCLIPath, name: "codex")
        copy.geminiCLIPath = CLILocator.resolvedPath(override: copy.geminiCLIPath, name: "gemini")
        return copy
    }

    /// The chosen API provider's key, or nil. Keys are read only when an API provider is in
    /// play, so a CLI-only setup never touches the keychain for Ask AI or Look Up.
    static func apiKey(for provider: ProviderID, chosen: ProviderID) -> String? {
        guard provider == chosen else { return nil }
        switch provider {
        case .openai: return AppEnvironment.current.secrets.load(account: "openai")
        case .anthropic: return AppEnvironment.current.secrets.load(account: "anthropic")
        case .claudeCLI, .codexCLI, .geminiCLI: return nil
        }
    }

    static func isProviderUsable(_ provider: ProviderID, settings: AISettings) -> Bool {
        let env = AppEnvironment.current
        let fm = FileManager.default
        func hasCLI(_ path: String?) -> Bool {
            guard let path, !path.isEmpty else { return false }
            return env.allowsCLIDiscovery ? fm.isExecutableFile(atPath: path) : true
        }
        switch provider {
        case .openai: return !(apiKey(for: .openai, chosen: .openai)?.isEmpty ?? true)
        case .anthropic: return !(apiKey(for: .anthropic, chosen: .anthropic)?.isEmpty ?? true)
        case .claudeCLI: return hasCLI(settings.claudeCLIPath)
        case .codexCLI: return hasCLI(settings.codexCLIPath)
        case .geminiCLI: return hasCLI(settings.geminiCLIPath)
        }
    }

    static func resolveUsableProvider(requested: ProviderID, settings: AISettings) -> ProviderID {
        if isProviderUsable(requested, settings: settings) { return requested }
        for fallback: ProviderID in [.claudeCLI, .codexCLI, .geminiCLI, .openai, .anthropic]
        where isProviderUsable(fallback, settings: settings) {
            return fallback
        }
        return requested
    }

    /// Single source of truth for the active non-tutor provider.
    var effectiveAskProvider: ProviderID {
        switch askTarget {
        case .provider(let chosen): return chosen
        case .tutor: return provider
        }
    }

    var askMode: AskMode {
        get { (askTarget == .tutor && tutorAvailable) ? .tutor : .ask }
        set {
            switch newValue {
            case .tutor where tutorAvailable:
                askTarget = .tutor
            case .ask, .tutor:
                askTarget = .provider(provider)
            }
        }
    }

    var askFocusState: AskFocusState {
        if let threadFocus = askThreadFocus, !threadFocus.text.isEmpty {
            if let live = selection, !live.text.isEmpty, live.text != threadFocus.text {
                return .diverged(threadFocus: threadFocus, pinned: askFocusPinned, liveSelection: live)
            }
            return .active(focus: threadFocus, pinned: askFocusPinned)
        }
        if let live = selection, !live.text.isEmpty {
            return .active(focus: live, pinned: askFocusPinned)
        }
        return .none
    }

    var isAskInFlight: Bool {
        if asking { return true }
        if case .inFlight = askTurns.last?.status { return true }
        return false
    }

    func configuredAlternateProviders(excluding current: ProviderID?) -> [ProviderID] {
        let currentSettings = settings
        return ProviderID.allCases.filter { candidate in
            guard candidate != current else { return false }
            if candidate.isCLI {
                let path: String?
                switch candidate {
                case .claudeCLI: path = currentSettings.claudeCLIPath
                case .codexCLI: path = currentSettings.codexCLIPath
                case .geminiCLI: path = currentSettings.geminiCLIPath
                default: path = nil
                }
                guard let path, !path.isEmpty else { return false }
                return AppEnvironment.current.allowsCLIDiscovery ? FileManager.default.isExecutableFile(atPath: path) : true
            }
            return true
        }
    }

    func openAskAI(prefill: String? = nil, pinSelection: SelectionContext? = nil) {
        if let pinSelection, !pinSelection.text.isEmpty {
            askThreadFocus = pinSelection
            askFocusPinned = true
            chatAnchor = pinSelection
            chatQuote = pinSelection.text
        }
        if let prefill {
            question = prefill
        }
        show(tab: .askAI, forceOpen: true)
        focusQuestion += 1
        DispatchQueue.main.async { [weak self] in
            self?.focusQuestion += 1
        }
    }

    func togglePinAskFocus() {
        switch askFocusState {
        case .none:
            askFocusPinned = false
        case .active(let focus, let pinned):
            askThreadFocus = focus
            askFocusPinned = !pinned
        case .diverged(let threadFocus, let pinned, _):
            askThreadFocus = threadFocus
            askFocusPinned = !pinned
        }
    }

    func switchAskFocusToLiveSelection() {
        guard let live = selection, !live.text.isEmpty else { return }
        stopAsk()
        askThreadFocus = live
        askFocusPinned = false
        chatAnchor = live
        chatQuote = live.text
        askTurns = []
        chat = []
        answer = ""
        answerLabel = ""
        aiSetup = nil
    }

    func clearAskFocus() {
        askThreadFocus = nil
        askFocusPinned = false
        chatAnchor = nil
        chatQuote = ""
        selection = nil
    }

    func clearAskThread() {
        askGeneration += 1
        activeAskTask?.cancel()
        activeAskTask = nil
        runner.cancel()
        asking = false
        askTurns = []
        chat = []
        answer = ""
        answerLabel = ""
        aiSetup = nil
        if !askFocusPinned {
            askThreadFocus = nil
            chatAnchor = nil
            chatQuote = ""
        }
    }

    func resetTutorSession() {
        claudeSessionID = nil
        onSaveVaultState?()
        showToast("Started a fresh Tutor session")
    }

    func askUsingActiveTarget(purpose: AIPurpose) {
        if askTarget == .tutor, usesVault && tutorAvailable {
            askTutor(command: nil, question: chatLabel(purpose))
        } else {
            ask(purpose: purpose, provider: effectiveAskProvider)
        }
    }

    func ask(purpose: AIPurpose, provider override: ProviderID? = nil, storeExplanationFor word: String? = nil) {
        let chosenOverride = override
        let requested = override ?? effectiveAskProvider
        let env = AppEnvironment.current
        let baseSettings = env.settings.load()
        self.settings = baseSettings

        // Cancel any previous in-flight ask safely and advance generation.
        askGeneration += 1
        let generation = askGeneration
        activeAskTask?.cancel()
        runner.cancel()
        let activeRunner = env.makeCommandRunner()
        runner = activeRunner
        asking = true

        // Resolve focus non-destructively: keep thread focus if active, else bind live selection.
        let resolvedFocusSelection: SelectionContext?
        if word != nil {
            resolvedFocusSelection = selection
        } else if let threadFocus = askThreadFocus, !threadFocus.text.isEmpty {
            resolvedFocusSelection = threadFocus
        } else if let live = selection, !live.text.isEmpty {
            askThreadFocus = live
            chatAnchor = live
            chatQuote = live.text
            resolvedFocusSelection = live
        } else {
            resolvedFocusSelection = nil
        }

        let historySnapshot = word == nil ? conversationHistory() : []
        let turnID: UUID?
        let startedAt = Date()

        if word == nil {
            let label = chatLabel(purpose)
            let initialPhase: AskPhase = bookText == nil
                ? .extractingBook
                : .running(providerLabel: requested.label, activity: nil, startedAt: startedAt)
            let turn = AskTurn(
                id: UUID(),
                prompt: label,
                purpose: purpose,
                tutorCommand: nil,
                createdAt: startedAt,
                status: .inFlight(phase: initialPhase, partialText: "")
            )
            turnID = turn.id
            askTurns.append(turn)
            chat.append(ReaderChatLine(id: UUID(), mine: true, text: label))
            chat.append(ReaderChatLine(id: UUID(), mine: false, text: ""))
            show(tab: .askAI, forceOpen: true)
        } else {
            turnID = nil
        }

        let focus = resolvedFocusSelection.map { Focus(quote: $0.text, page: $0.page, section: $0.section, cfi: $0.cfi) }
        let directory = Paths.join(NSTemporaryDirectory(), "reader-ai-\(UUID().uuidString)")
        let originalBookPath = bookURL.path
        let existingBookText = bookText
        let pendingTextTask = bookTextTask

        activeAskTask = Task.detached(priority: .userInitiated) { [weak self] in
            defer { try? FileManager.default.removeItem(atPath: directory) }
            let resolvedBookText: BookText?
            if let existingBookText {
                resolvedBookText = existingBookText
            } else if let pendingTextTask {
                resolvedBookText = await pendingTextTask.value
            } else {
                resolvedBookText = nil
            }
            guard let resolvedBookText else {
                await MainActor.run {
                    guard let self, self.askGeneration == generation else { return }
                    let diagnostic = AIErrorDiagnostic(
                        kind: .processFailed(provider: requested, exitCode: -1),
                        headline: "This book has no extracted text yet.",
                        recoveryHint: "Scanned PDFs without a text layer cannot be sent to Ask AI."
                    )
                    self.answer = diagnostic.headline
                    if let turnID {
                        self.updateTurn(turnID) { $0.status = .failed(diagnostic: diagnostic, partialText: "") }
                    }
                    if let last = self.chat.indices.last { self.chat[last].text = diagnostic.headline }
                    self.asking = false
                }
                return
            }

            let resolvedSettings = Self.withResolvedCLIs(baseSettings)
            let chosen = Self.resolveUsableProvider(
                requested: chosenOverride ?? requested,
                settings: resolvedSettings
            )
            let providerStart = Date()

            if word == nil, let turnID {
                await MainActor.run {
                    guard let self, self.askGeneration == generation else { return }
                    self.updateTurn(turnID) { turn in
                        if case .inFlight(_, let partial) = turn.status {
                            turn.status = .inFlight(
                                phase: .running(providerLabel: chosen.label, activity: nil, startedAt: providerStart),
                                partialText: partial
                            )
                        }
                    }
                }
            }

            let router = AIRouter(
                settings: resolvedSettings,
                openAIKey: Self.apiKey(for: .openai, chosen: chosen),
                anthropicKey: Self.apiKey(for: .anthropic, chosen: chosen),
                transport: env.http,
                runner: activeRunner,
                onDelta: { _ in },
                onEvent: { [weak self] event in
                    guard word == nil, let turnID else { return }
                    Task { @MainActor in
                        guard let self, self.askGeneration == generation else { return }
                        switch event {
                        case .phase(let activity):
                            self.updateTurn(turnID) { turn in
                                if case .inFlight(_, let partial) = turn.status {
                                    let phase: AskPhase = activity == "Staging workspace…"
                                        ? .stagingWorkspace
                                        : .running(providerLabel: chosen.label, activity: activity, startedAt: providerStart)
                                    turn.status = .inFlight(phase: phase, partialText: partial)
                                }
                            }
                        case .textDelta(let delta):
                            self.updateTurn(turnID) { turn in
                                if case .inFlight(_, let partial) = turn.status {
                                    let next = partial + delta
                                    turn.status = .inFlight(
                                        phase: .streaming(providerLabel: chosen.label, startedAt: providerStart),
                                        partialText: next
                                    )
                                    self.answer = next
                                    if let last = self.chat.indices.last { self.chat[last].text = next }
                                }
                            }
                        }
                    }
                }
            )

            do {
                let result = try await router.answer(
                    book: resolvedBookText,
                    focus: focus,
                    purpose: purpose,
                    history: historySnapshot,
                    provider: chosen,
                    cliDirectory: directory,
                    originalBookPath: originalBookPath,
                    fs: env.fs
                )
                let elapsed = Date().timeIntervalSince(providerStart)
                await MainActor.run {
                    guard let self, self.askGeneration == generation else { return }
                    if resolvedSettings != self.settings {
                        self.settings = resolvedSettings
                        env.settings.save(resolvedSettings)
                    }
                    self.aiSetup = nil
                    if let word {
                        if let index = self.package.words.words.firstIndex(where: { WordStore.normalize($0.word) == WordStore.normalize(word) }) {
                            self.package.words.words[index].explanation = result.text
                            self.package.words.words[index].explanationProvider = chosen.label
                            if self.package.words.words[index].definition.isEmpty || self.package.words.words[index].definition == "No dictionary entry." {
                                self.package.words.words[index].definition = VocabularyFile.shortMeaning(result.text)
                            }
                            self.dirty()
                        }
                        let existingDefinition: String
                        switch self.lookup?.status {
                        case .loading(_, _, let preliminary) where preliminary != nil:
                            existingDefinition = preliminary!
                        case .ready(let definition, _, _, _) where !definition.isEmpty:
                            existingDefinition = definition
                        case .cached(let definition, _, _, _) where !definition.isEmpty:
                            existingDefinition = definition
                        default:
                            existingDefinition = VocabularyFile.shortMeaning(result.text)
                        }
                        self.lookup?.providerLabel = result.providerLabel
                        self.lookup?.status = .ready(
                            definition: existingDefinition,
                            explanation: result.text,
                            providerLabel: result.providerLabel,
                            fallbackFrom: nil
                        )
                    } else {
                        self.answer = result.text
                        self.answerLabel = result.providerLabel
                        if let turnID {
                            self.updateTurn(turnID) {
                                $0.status = .completed(
                                    text: result.text,
                                    provider: chosen,
                                    providerLabel: chosen.label,
                                    elapsedSeconds: elapsed
                                )
                            }
                        }
                        if let last = self.chat.indices.last { self.chat[last].text = result.text }
                    }
                    self.asking = false
                }
            } catch {
                let diagnostic = AIErrorDiagnostic.from(error, provider: chosen)
                await MainActor.run {
                    guard let self, self.askGeneration == generation else { return }
                    if diagnostic.needsSettings { self.aiSetup = diagnostic.userMessage }
                    if word != nil {
                        let fallback: String?
                        if case .loading(_, _, let preliminary) = self.lookup?.status {
                            fallback = preliminary
                        } else {
                            fallback = nil
                        }
                        self.lookup?.status = .failed(diagnostic: diagnostic, fallbackDefinition: fallback)
                    } else {
                        self.answer = diagnostic.headline
                        self.answerLabel = ""
                        if let turnID {
                            self.updateTurn(turnID) { turn in
                                let partial: String
                                if case .inFlight(_, let existing) = turn.status { partial = existing } else { partial = "" }
                                if diagnostic.kind == .cancelled {
                                    turn.status = .cancelled(partialText: partial)
                                } else {
                                    turn.status = .failed(diagnostic: diagnostic, partialText: partial)
                                }
                            }
                        }
                        if let last = self.chat.indices.last { self.chat[last].text = diagnostic.headline }
                    }
                    self.asking = false
                }
            }
        }
    }

    private func conversationHistory() -> [ConversationTurn] {
        var turns: [ConversationTurn] = []
        for item in askTurns {
            if case .completed(let text, _, _, _) = item.status, !text.isEmpty {
                turns.append(ConversationTurn(role: .user, text: item.prompt))
                turns.append(ConversationTurn(role: .assistant, text: text))
            }
        }
        return turns
    }

    func updateTurn(_ id: UUID, mutate: (inout AskTurn) -> Void) {
        guard let index = askTurns.firstIndex(where: { $0.id == id }) else { return }
        mutate(&askTurns[index])
    }

    private func chatLabel(_ purpose: AIPurpose) -> String {
        switch purpose {
        case .ask(let text): return text
        case .explainWord(let word): return "Define \(word)"
        case .explainSimply: return "Explain"
        case .summarizeSection: return "Summarize"
        case .suggestNote: return "Suggest a note"
        }
    }

    func withSelection(_ body: @escaping () -> Void) {
        guard let onCaptureSelection else {
            body()
            return
        }
        onCaptureSelection(body)
    }

    func askCurrentQuestion() {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        question = ""
        if askPromptHistory.last != text {
            askPromptHistory.append(text)
            if askPromptHistory.count > 40 { askPromptHistory.removeFirst() }
        }
        switch askTarget {
        case .tutor where usesVault && tutorAvailable:
            askTutor(command: nil, question: text)
        case .tutor:
            ask(purpose: .ask(text), provider: provider)
        case .provider(let chosen):
            ask(purpose: .ask(text), provider: chosen)
        }
    }

    func retryAskTurn(id: UUID) {
        guard let index = askTurns.firstIndex(where: { $0.id == id }) else { return }
        let turn = askTurns[index]
        askTurns.remove(at: index)
        if let tutorCommand = turn.tutorCommand {
            askTutor(command: tutorCommand, question: "")
        } else if let purpose = turn.purpose {
            askUsingActiveTarget(purpose: purpose)
        } else if askTarget == .tutor, usesVault && tutorAvailable {
            askTutor(command: nil, question: turn.prompt)
        } else {
            ask(purpose: .ask(turn.prompt), provider: effectiveAskProvider)
        }
    }

    func switchProviderAndRetry(turnID: UUID, provider newProvider: ProviderID) {
        askTarget = .provider(newProvider)
        guard let index = askTurns.firstIndex(where: { $0.id == turnID }) else { return }
        let turn = askTurns[index]
        askTurns.remove(at: index)
        let purpose = turn.purpose ?? .ask(turn.prompt)
        ask(purpose: purpose, provider: newProvider)
    }

    func stopAsk() {
        askGeneration += 1
        activeAskTask?.cancel()
        activeAskTask = nil
        runner.cancel()
        asking = false
        if let lastIndex = askTurns.indices.last,
           case .inFlight(_, let partial) = askTurns[lastIndex].status {
            askTurns[lastIndex].status = .cancelled(partialText: partial)
        }
    }

    func saveAnswerAsNote(turnID: UUID? = nil) {
        let bodyText: String
        let providerRaw: String?
        if let turnID, let turn = askTurns.first(where: { $0.id == turnID }) {
            guard case .completed(let text, let turnProvider, _, _) = turn.status, !text.isEmpty else { return }
            bodyText = text
            providerRaw = (turnProvider ?? effectiveAskProvider).rawValue
        } else {
            guard !answer.isEmpty else { return }
            bodyText = answer
            if let turn = askTurns.last(where: {
                if case .completed = $0.status { return true }
                return false
            }), case .completed(_, let turnProvider, _, _) = turn.status {
                providerRaw = (turnProvider ?? effectiveAskProvider).rawValue
            } else {
                providerRaw = effectiveAskProvider.rawValue
            }
        }
        if let anchor = askThreadFocus ?? chatAnchor ?? selection {
            addNote(to: anchor, body: bodyText, ai: true, provider: providerRaw)
            showToast("Saved answer as note")
            return
        }
        let now = ISO8601Clock.string()
        editAnnotations("Add Note") {
            let created = AnnotationEdit.addNote(
                toSelection: AnnotationAnchor(text: sectionTitle.isEmpty ? "Page note" : sectionTitle, page: page, section: sectionTitle),
                color: package.state.lastHighlightColor,
                highlightID: nil,
                noteID: IDs.make("h"),
                now: now,
                package: &package
            )
            if let id = created.note?.id {
                AnnotationEdit.updateNoteBody(id: id, body: bodyText, now: now, package: &package)
                if let idx = package.notes.notes.firstIndex(where: { $0.id == id }) {
                    package.notes.notes[idx].origin = .ai(provider: providerRaw)
                }
            }
        }
        showToast("Saved answer as note")
    }

    func copyCitation() -> String? {
        guard let selection else { return nil }
        let where_ = locationLabel(selection)
        return "\(selection.text) — \(bookURL.deletingPathExtension().lastPathComponent), \(where_)"
    }

    func locationLabel(_ selection: SelectionContext) -> String {
        if let page = selection.page { return "p. \(page)" }
        if let section = selection.section { return section }
        return sectionTitle
    }
}
