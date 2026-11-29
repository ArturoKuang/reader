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

    static func resolveUsableProvider(requested: ProviderID, settings: AISettings) -> ProviderID {
        let env = AppEnvironment.current
        let fm = FileManager.default
        func hasCLI(_ path: String?) -> Bool {
            guard let path, !path.isEmpty else { return false }
            return env.allowsCLIDiscovery ? fm.isExecutableFile(atPath: path) : true
        }
        func isUsable(_ provider: ProviderID) -> Bool {
            switch provider {
            case .openai: return !(apiKey(for: .openai, chosen: .openai)?.isEmpty ?? true)
            case .anthropic: return !(apiKey(for: .anthropic, chosen: .anthropic)?.isEmpty ?? true)
            case .claudeCLI: return hasCLI(settings.claudeCLIPath)
            case .codexCLI: return hasCLI(settings.codexCLIPath)
            case .geminiCLI: return hasCLI(settings.geminiCLIPath)
            }
        }
        if isUsable(requested) { return requested }
        for fallback: ProviderID in [.claudeCLI, .codexCLI, .geminiCLI, .openai, .anthropic] where isUsable(fallback) {
            return fallback
        }
        return requested
    }

    func ask(purpose: AIPurpose, provider override: ProviderID? = nil, storeExplanationFor word: String? = nil) {
        let chosenOverride = override
        let requested = override ?? provider
        asking = true
        if word == nil {
            let quote = selection?.text ?? ""
            if quote != chatQuote {
                chatQuote = quote
                chatAnchor = selection
                chat = []
            }
            chat.append(ReaderChatLine(id: UUID(), mine: true, text: chatLabel(purpose)))
            chat.append(ReaderChatLine(id: UUID(), mine: false, text: ""))
            show(tab: .askAI)
        }
        let focus = selection.map { Focus(quote: $0.text, page: $0.page, section: $0.section, cfi: $0.cfi) }
        let env = AppEnvironment.current
        let directory = Paths.join(NSTemporaryDirectory(), "reader-ai-\(UUID().uuidString)")
        let baseSettings = env.settings.load()
        self.settings = baseSettings
        activeAskTask?.cancel()
        runner.cancel()
        let activeRunner = env.makeCommandRunner()
        runner = activeRunner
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
                    guard let self else { return }
                    let message = "This book has no extracted text yet."
                    self.answer = message
                    if let last = self.chat.indices.last { self.chat[last].text = message }
                    self.asking = false
                }
                return
            }
            let resolvedSettings = Self.withResolvedCLIs(baseSettings)
            let chosen = Self.resolveUsableProvider(
                requested: chosenOverride ?? requested,
                settings: resolvedSettings
            )
            let router = AIRouter(
                settings: resolvedSettings,
                openAIKey: Self.apiKey(for: .openai, chosen: chosen),
                anthropicKey: Self.apiKey(for: .anthropic, chosen: chosen),
                transport: env.http,
                runner: activeRunner
            ) { [weak self] partial in
                guard !chosen.isCLI else { return }
                Task { @MainActor in
                    if word == nil {
                        self?.answer = partial
                        if let last = self?.chat.indices.last { self?.chat[last].text = partial }
                    }
                }
            }
            do {
                let result = try await router.answer(
                    book: resolvedBookText,
                    focus: focus,
                    purpose: purpose,
                    provider: chosen,
                    cliDirectory: directory,
                    originalBookPath: originalBookPath,
                    fs: env.fs
                )
                await MainActor.run {
                    guard let self else { return }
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
                        case .loading(let preliminary) where preliminary != nil:
                            existingDefinition = preliminary!
                        case .ready(let definition, _) where !definition.isEmpty:
                            existingDefinition = definition
                        default:
                            existingDefinition = VocabularyFile.shortMeaning(result.text)
                        }
                        self.lookup?.providerLabel = result.providerLabel
                        self.lookup?.status = .ready(definition: existingDefinition, explanation: result.text)
                    } else {
                        self.answer = result.text
                        self.answerLabel = result.providerLabel
                        if let last = self.chat.indices.last { self.chat[last].text = result.text }
                    }
                    self.asking = false
                }
            } catch {
                let needsSettings = (error as? AIError)?.needsSettings ?? false
                let message = error is CancellationError ? "Stopped." : AIError.displayMessage(for: error)
                await MainActor.run {
                    guard let self else { return }
                    if needsSettings { self.aiSetup = message }
                    if word != nil {
                        let fallback: String?
                        if case .loading(let preliminary) = self.lookup?.status {
                            fallback = preliminary
                        } else {
                            fallback = nil
                        }
                        self.lookup?.status = .failed(
                            message: message,
                            fallbackDefinition: fallback,
                            needsSettings: needsSettings
                        )
                    } else {
                        self.answer = message
                        self.answerLabel = ""
                        if let last = self.chat.indices.last { self.chat[last].text = message }
                    }
                    self.asking = false
                }
            }
        }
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
        switch askTarget {
        case .tutor where usesVault && tutorAvailable:
            askTutor(command: nil, question: text)
        case .tutor:
            ask(purpose: .ask(text), provider: provider)
        case .provider(let chosen):
            ask(purpose: .ask(text), provider: chosen)
        }
    }

    func stopAsk() {
        activeAskTask?.cancel()
        activeAskTask = nil
        runner.cancel()
        asking = false
    }

    func saveAnswerAsNote() {
        guard !answer.isEmpty else { return }
        if let anchor = chatAnchor {
            addNote(to: anchor, body: answer, ai: true, provider: provider.rawValue)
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
                AnnotationEdit.updateNoteBody(id: id, body: answer, now: now, package: &package)
            }
        }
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

    func askTutor(command: TutorCommand?, question: String) {
        guard let bookFolder, tutorAvailable else { return }
        let env = AppEnvironment.current
        let passage = selection?.text ?? ""
        let chapter = ChapterFiles.number(in: selection?.section ?? sectionTitle)
        let nearby = ConceptsFile.suggested(passage: passage, concepts: concepts, chapter: chapter)
        let file = chapter.flatMap { ChapterFiles.chapterTextFile(bookFolder: bookFolder, chapter: $0, fs: env.fs) }
        let prompt = TutorPrompt.message(passage: passage, chapter: chapter, chapterFile: file, concepts: nearby, question: question, command: command)
        let event = TutorExchange(
            bookID: Paths.name(bookFolder),
            chapter: chapter,
            conceptIDs: nearby.map(\.id),
            passageCharacterCount: passage.count,
            date: isoDay(env.clock.now()),
            eventID: "reader-\(UUID().uuidString.lowercased())"
        )
        let quote = selection?.text ?? ""
        if quote != chatQuote {
            chatQuote = quote
            chatAnchor = selection
            chat = []
        }
        let spoken: String
        if let command {
            spoken = question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? command.slash : "\(command.slash) \(question.trimmingCharacters(in: .whitespacesAndNewlines))"
        } else {
            spoken = question
        }
        tutorLines.append("You: \(spoken)")
        chat.append(ReaderChatLine(id: UUID(), mine: true, text: spoken))
        asking = true
        show(tab: .askAI)
        let executable: String
        if env.allowsCLIDiscovery {
            executable = ClaudeExecutable.resolve(
                override: settings.claudeCLIPath,
                home: NSHomeDirectory(),
                fileExists: { FileManager.default.isExecutableFile(atPath: $0) },
                loginShellPath: { CLILocator.loginCommand("claude") }
            )
        } else {
            executable = settings.claudeCLIPath ?? "claude"
        }
        let invocation = ClaudeCommand.tutorInvocation(
            executable: executable,
            prompt: prompt,
            workingDirectory: bookFolder,
            sessionID: claudeSessionID
        )
        activeAskTask?.cancel()
        runner.cancel()
        let activeRunner = env.makeCommandRunner()
        runner = activeRunner
        activeAskTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let result = try activeRunner.run(invocation, timeout: 180) { _ in }
                let text = result.cancelled
                    ? "Stopped."
                    : ((try? CLIOutput.parseClaude(result.stdout)) ?? result.stdout)
                let resumed = CLIOutput.claudeSessionID(result.stdout)
                await MainActor.run {
                    guard let self else { return }
                    if result.exitCode == 0, !result.timedOut, !result.cancelled {
                        self.appendTutorEvent(event)
                    }
                    if let resumed, !resumed.isEmpty {
                        self.claudeSessionID = resumed
                        self.onSaveVaultState?()
                    }
                    self.answer = text
                    self.tutorLines.append(text)
                    self.chat.append(ReaderChatLine(id: UUID(), mine: false, text: text))
                    self.asking = false
                    self.answerLabel = "Answered by Claude Code in this vault"
                }
            } catch {
                await MainActor.run {
                    self?.tutorLines.append(error.localizedDescription)
                    self?.asking = false
                }
            }
        }
    }

    private func appendTutorEvent(_ event: TutorExchange) {
        guard let bookFolder else { return }
        let path = Paths.join(bookFolder, "learning/events.jsonl")
        let fs = AppEnvironment.current.fs
        try? fs.createDirectory(Paths.parent(path))
        let existing = (try? fs.readString(path)) ?? ""
        let line = event.jsonLine()
        let next = existing.isEmpty || existing.hasSuffix("\n") ? existing + line + "\n" : existing + "\n" + line + "\n"
        try? fs.writeString(path, next)
    }

    private func isoDay(_ date: Date) -> String {
        let calendar = Calendar(identifier: .gregorian)
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
