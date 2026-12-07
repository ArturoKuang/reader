import AppKit
import ReaderCore

extension ReaderSession {
    func askTutor(command: TutorCommand?, question: String) {
        guard let bookFolder, tutorAvailable else { return }
        let env = AppEnvironment.current
        let activeSelection = askThreadFocus ?? selection
        let passage = activeSelection?.text ?? ""
        let chapter = ChapterFiles.number(in: activeSelection?.section ?? sectionTitle)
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
        if askThreadFocus == nil, let live = selection, !live.text.isEmpty {
            askThreadFocus = live
            chatAnchor = live
            chatQuote = live.text
        }
        let spoken: String
        if let command {
            let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
            spoken = trimmed.isEmpty ? command.slash : "\(command.slash) \(trimmed)"
        } else {
            spoken = question
        }

        askGeneration += 1
        let generation = askGeneration
        let startedAt = Date()
        let turn = AskTurn(
            id: UUID(),
            prompt: spoken,
            purpose: nil,
            tutorCommand: command,
            createdAt: startedAt,
            status: .inFlight(
                phase: .running(providerLabel: "Vault Tutor", activity: claudeSessionID == nil ? "New session" : "Resumed session", startedAt: startedAt),
                partialText: ""
            )
        )
        let turnID = turn.id
        askTurns.append(turn)
        chat.append(ReaderChatLine(id: UUID(), mine: true, text: spoken))
        chat.append(ReaderChatLine(id: UUID(), mine: false, text: ""))
        asking = true
        show(tab: .askAI, forceOpen: true)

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
            let streamParser = CLIStreamParser(provider: .claudeCLI)
            do {
                let result = try activeRunner.run(invocation, timeout: 180) { chunk in
                    let events = streamParser.feed(chunk)
                    guard !events.isEmpty else { return }
                    Task { @MainActor in
                        guard let self, self.askGeneration == generation else { return }
                        for ev in events {
                            switch ev {
                            case .phase(let activity):
                                self.updateTurn(turnID) { t in
                                    if case .inFlight(_, let partial) = t.status {
                                        t.status = .inFlight(phase: .running(providerLabel: "Vault Tutor", activity: activity, startedAt: startedAt), partialText: partial)
                                    }
                                }
                            case .textDelta(let delta):
                                self.updateTurn(turnID) { t in
                                    if case .inFlight(_, let partial) = t.status {
                                        let next = partial + delta
                                        t.status = .inFlight(phase: .streaming(providerLabel: "Vault Tutor", startedAt: startedAt), partialText: next)
                                        self.answer = next
                                        if let last = self.chat.indices.last { self.chat[last].text = next }
                                    }
                                }
                            }
                        }
                    }
                }
                if result.cancelled { throw AIErrorDiagnostic.cancelled() }
                if result.timedOut { throw AIErrorDiagnostic.timeout(provider: .claudeCLI, seconds: 180) }
                let parsedText: String
                do {
                    parsedText = try CLIOutput.parseClaude(result.stdout)
                } catch {
                    if result.exitCode != 0 {
                        throw AIErrorDiagnostic.classifyCLI(provider: .claudeCLI, exitCode: result.exitCode, stdout: result.stdout, stderr: result.stderr)
                    }
                    throw AIErrorDiagnostic.from(error, provider: .claudeCLI)
                }
                let resumed = CLIOutput.claudeSessionID(result.stdout)
                let elapsed = Date().timeIntervalSince(startedAt)
                await MainActor.run {
                    guard let self, self.askGeneration == generation else { return }
                    if result.exitCode == 0 {
                        self.appendTutorEvent(event)
                    }
                    if let resumed, !resumed.isEmpty {
                        self.claudeSessionID = resumed
                        self.onSaveVaultState?()
                    }
                    self.answer = parsedText
                    self.answerLabel = "Answered by Claude Code in this vault"
                    self.updateTurn(turnID) {
                        $0.status = .completed(
                            text: parsedText,
                            provider: .claudeCLI,
                            providerLabel: "Vault Tutor",
                            elapsedSeconds: elapsed
                        )
                    }
                    if let last = self.chat.indices.last { self.chat[last].text = parsedText }
                    self.asking = false
                }
            } catch {
                let diagnostic = AIErrorDiagnostic.from(error, provider: .claudeCLI)
                await MainActor.run {
                    guard let self, self.askGeneration == generation else { return }
                    self.answer = diagnostic.headline
                    self.updateTurn(turnID) { t in
                        let partial: String
                        if case .inFlight(_, let existing) = t.status { partial = existing } else { partial = "" }
                        if diagnostic.kind == .cancelled {
                            t.status = .cancelled(partialText: partial)
                        } else {
                            t.status = .failed(diagnostic: diagnostic, partialText: partial)
                        }
                    }
                    if let last = self.chat.indices.last { self.chat[last].text = diagnostic.headline }
                    self.asking = false
                }
            }
        }
    }

    // MARK: - Opt-in Suggested Notes (NotePopover)

    func suggestNote(
        quote: String,
        page: Int?,
        section: String?,
        onState: @escaping @Sendable (NoteSuggestionState) -> Void
    ) {
        let trimmed = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        noteSuggestTask?.cancel()
        noteSuggestRunner.cancel()
        let env = AppEnvironment.current
        let activeRunner = env.makeCommandRunner()
        noteSuggestRunner = activeRunner
        let baseSettings = env.settings.load()
        self.settings = baseSettings
        let requested = effectiveAskProvider
        let title = bookURL.deletingPathExtension().lastPathComponent
        onState(.loading(providerLabel: requested.label))

        noteSuggestTask = Task.detached(priority: .userInitiated) { [weak self] in
            let tmpDir = Paths.join(NSTemporaryDirectory(), "reader-suggest-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(atPath: tmpDir) }
            let resolvedSettings = Self.withResolvedCLIs(baseSettings)
            let chosen = Self.resolveUsableProvider(requested: requested, settings: resolvedSettings)
            await MainActor.run {
                onState(.loading(providerLabel: chosen.label))
            }
            let pageMarker = page.map { "p. \($0)" } ?? "p. 1"
            let passageBook = BookText(
                title: title,
                pages: [BookPage(marker: pageMarker, section: section, text: trimmed, page: page)]
            )
            let focus = Focus(quote: trimmed, page: page, section: section)
            let router = AIRouter(
                settings: resolvedSettings,
                openAIKey: Self.apiKey(for: .openai, chosen: chosen),
                anthropicKey: Self.apiKey(for: .anthropic, chosen: chosen),
                transport: env.http,
                runner: activeRunner
            )
            do {
                let result = try await router.answer(
                    book: passageBook,
                    focus: focus,
                    purpose: .suggestNote,
                    provider: chosen,
                    cliDirectory: tmpDir,
                    originalBookPath: nil,
                    fs: env.fs,
                    timeout: 45
                )
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard self != nil else { return }
                    onState(.ready(draft: result.text.trimmingCharacters(in: .whitespacesAndNewlines), providerLabel: chosen.label))
                }
            } catch {
                guard !Task.isCancelled else { return }
                let diagnostic = AIErrorDiagnostic.from(error, provider: chosen)
                if diagnostic.kind == .cancelled { return }
                await MainActor.run {
                    guard self != nil else { return }
                    onState(.failed(diagnostic: diagnostic))
                }
            }
        }
    }

    func cancelNoteSuggestion() {
        noteSuggestTask?.cancel()
        noteSuggestTask = nil
        noteSuggestRunner.cancel()
    }

    private func appendTutorEvent(_ event: TutorExchange) {
        guard let bookFolder else { return }
        let path = Paths.join(bookFolder, "learning/events.jsonl")
        let fs = AppEnvironment.current.fs
        onVaultHoldOwnWrite?()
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
