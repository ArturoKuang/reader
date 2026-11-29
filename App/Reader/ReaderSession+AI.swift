import AppKit
import ReaderCore

extension ReaderSession {
    /// Returns the best available definition text for display or export, falling back to
    /// the AI plain-language explanation when `definition` is blank or an old placeholder.
    static func effectiveDefinition(for word: WordEntry) -> String {
        let trimmed = word.definition.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && trimmed != "No dictionary entry." {
            return trimmed
        }
        return word.explanation?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    func lookUp() {
        guard let selection else { return }
        let word = selection.text.split(whereSeparator: { !$0.isLetter && $0 != "'" && $0 != "’" && $0 != "-" }).first.map(String.init) ?? selection.text
        let term = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        performLookUp(term: term, selection: selection, recordOccurrence: true)
    }

    func retryLookup() {
        guard let term = lastLookupTerm, let selection = lastLookupSelection ?? self.selection else { return }
        performLookUp(term: term, selection: selection, recordOccurrence: false)
    }

    func dismissLookup() {
        lookupGeneration += 1
        lookupRunner.cancel()
        lookup = nil
    }

    private func performLookUp(term: String, selection: SelectionContext, recordOccurrence: Bool) {
        let rawDefinition = ReaderDictionaryDefinition(term)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let dictDefinition: String? = (rawDefinition.isEmpty || rawDefinition.hasPrefix("Error") || rawDefinition.contains("ReaderFailure"))
            ? nil
            : VocabularyFile.shortMeaning(rawDefinition)
        let normalized = WordStore.normalize(term)
        let existing = package.words.words.first { WordStore.normalize($0.word) == normalized }
        let existingDef = existing.map(Self.effectiveDefinition(for:)) ?? ""
        let initialDef = !existingDef.isEmpty ? existingDef : (dictDefinition ?? "")
        let sentence = selection.sentence.isEmpty ? selection.text : selection.sentence

        let undo: WordUndo
        if recordOccurrence {
            let occurrence = LookupEntry(
                id: IDs.make("l"),
                page: selection.page,
                cfi: selection.cfi,
                section: selection.section,
                quote: term,
                prefix: selection.prefix,
                suffix: selection.suffix,
                sentence: sentence,
                date: ISO8601Clock.string()
            )
            undo = WordStore.record(
                words: &package.words.words,
                word: term,
                definition: initialDef,
                explanation: existing?.explanation,
                explanationProvider: existing?.explanationProvider,
                occurrence: occurrence,
                id: "w_\(normalized)"
            )
            lastLookupUndo = undo
            dirty()
        } else {
            undo = lookup?.undo ?? lastLookupUndo ?? WordUndo(word: normalized, previous: existing)
        }

        lastLookupSelection = selection
        lastLookupTerm = term
        lookupGeneration += 1
        let generation = lookupGeneration
        lookupRunner.cancel()
        let env = AppEnvironment.current
        let activeRunner = env.makeCommandRunner()
        lookupRunner = activeRunner

        let currentSettings = env.settings.load()
        self.settings = currentSettings
        let cachedCandidates = FastLookupRouter.shared.candidates(
            claudePath: currentSettings.claudeCLIPath,
            codexPath: currentSettings.codexCLIPath,
            geminiPath: currentSettings.geminiCLIPath
        )
        let initialProviderLabel: String
        if currentSettings.fastLookupEnabled {
            initialProviderLabel = cachedCandidates.first?.label ?? "Sonnet · low effort"
        } else {
            let chosen = currentSettings.lookupUsesDefault ? currentSettings.defaultProvider : currentSettings.lookupProvider
            initialProviderLabel = chosen.label
        }

        let preliminary = (dictDefinition ?? initialDef).trimmingCharacters(in: .whitespacesAndNewlines)
        lookup = LookupPresentation(
            word: normalized,
            partOfSpeech: existing?.partOfSpeech ?? "",
            sentence: sentence,
            location: locationLabel(selection),
            providerLabel: initialProviderLabel,
            undo: undo,
            status: .loading(preliminaryDefinition: preliminary.isEmpty ? nil : preliminary)
        )
        onPresentLookup?()

        let bookTitle = bookURL.deletingPathExtension().lastPathComponent
        let section = selection.section ?? sectionTitle
        let capturedBookText = bookText
        let originalBookPath = bookURL.path

        Task.detached(priority: .userInitiated) { [weak self] in
            let resolvedSettings = Self.withResolvedCLIs(currentSettings)
            let tmpDir = Paths.join(NSTemporaryDirectory(), "reader-lookup-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(atPath: tmpDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(atPath: tmpDir) }

            do {
                let outcome: (result: WordDefinitionResult, providerLabel: String, provider: ProviderID)
                let fastCandidates = FastLookupRouter.shared.candidates(
                    claudePath: resolvedSettings.claudeCLIPath,
                    codexPath: resolvedSettings.codexCLIPath,
                    geminiPath: resolvedSettings.geminiCLIPath
                )

                if resolvedSettings.fastLookupEnabled && !fastCandidates.isEmpty {
                    outcome = try FastLookupRouter.shared.lookup(
                        word: term,
                        sentence: sentence,
                        bookTitle: bookTitle,
                        section: section,
                        candidates: fastCandidates,
                        workingDirectory: tmpDir,
                        runner: activeRunner,
                        timeout: 45
                    )
                } else {
                    let chosen = Self.resolveUsableProvider(
                        requested: resolvedSettings.lookupUsesDefault ? resolvedSettings.defaultProvider : resolvedSettings.lookupProvider,
                        settings: resolvedSettings
                    )
                    if chosen.isCLI, !fastCandidates.isEmpty,
                       let match = fastCandidates.first(where: { $0.provider == chosen }) {
                        outcome = try FastLookupRouter.shared.lookup(
                            word: term,
                            sentence: sentence,
                            bookTitle: bookTitle,
                            section: section,
                            candidates: [match],
                            workingDirectory: tmpDir,
                            runner: activeRunner,
                            timeout: 45
                        )
                    } else {
                        let prompt = WordLookupParser.prompt(word: term, sentence: sentence, bookTitle: bookTitle, section: section)
                        let fallbackBook = capturedBookText ?? BookText(title: bookTitle, pages: [BookPage(marker: "p. 1", section: section, text: sentence, page: selection.page)])
                        let focus = Focus(quote: selection.text, page: selection.page, section: selection.section, cfi: selection.cfi)
                        let router = AIRouter(
                            settings: resolvedSettings,
                            openAIKey: Self.apiKey(for: .openai, chosen: chosen),
                            anthropicKey: Self.apiKey(for: .anthropic, chosen: chosen),
                            transport: env.http,
                            runner: activeRunner
                        )
                        let aiResult = try await router.answer(
                            book: fallbackBook,
                            focus: focus,
                            purpose: .ask(prompt),
                            provider: chosen,
                            cliDirectory: tmpDir,
                            originalBookPath: originalBookPath,
                            fs: env.fs,
                            timeout: 45
                        )
                        outcome = (WordLookupParser.parse(aiResult.text), chosen.label, chosen)
                    }
                }

                await MainActor.run {
                    guard let self, self.lookupGeneration == generation else { return }
                    if resolvedSettings != self.settings {
                        self.settings = resolvedSettings
                        env.settings.save(resolvedSettings)
                    }
                    let parsed = outcome.result
                    if let index = self.package.words.words.firstIndex(where: { WordStore.normalize($0.word) == normalized }) {
                        if !parsed.definition.isEmpty {
                            self.package.words.words[index].definition = parsed.definition
                        }
                        if !parsed.partOfSpeech.isEmpty {
                            self.package.words.words[index].partOfSpeech = parsed.partOfSpeech
                        }
                        self.package.words.words[index].explanation = parsed.inContext.isEmpty ? parsed.definition : parsed.inContext
                        self.package.words.words[index].explanationProvider = outcome.providerLabel
                        self.dirty()
                    }
                    self.lookup?.partOfSpeech = parsed.partOfSpeech
                    let finalDefinition = parsed.definition.isEmpty ? preliminary : parsed.definition
                    self.lookup?.providerLabel = outcome.providerLabel
                    self.lookup?.status = .ready(definition: finalDefinition, explanation: parsed.inContext)
                }
            } catch {
                let needsSettings: Bool
                if let aiError = error as? AIError {
                    switch aiError {
                    case .missingKey, .missingCLI: needsSettings = true
                    case .failed: needsSettings = false
                    }
                } else {
                    needsSettings = false
                }
                let message = (error as? AIError)?.userMessage ?? (error as? ReaderFailure)?.message ?? error.localizedDescription
                await MainActor.run {
                    guard let self, self.lookupGeneration == generation else { return }
                    if needsSettings { self.aiSetup = message }
                    self.lookup?.status = .failed(
                        message: message,
                        fallbackDefinition: preliminary.isEmpty ? nil : preliminary,
                        needsSettings: needsSettings
                    )
                }
            }
        }
    }

    private static func withResolvedCLIs(_ base: AISettings) -> AISettings {
        guard AppEnvironment.current.allowsCLIDiscovery else { return base }
        var copy = base
        copy.claudeCLIPath = CLILocator.resolvedPath(override: copy.claudeCLIPath, name: "claude")
        copy.codexCLIPath = CLILocator.resolvedPath(override: copy.codexCLIPath, name: "codex")
        copy.geminiCLIPath = CLILocator.resolvedPath(override: copy.geminiCLIPath, name: "gemini")
        return copy
    }

    /// The chosen API provider's key, or nil. Keys are read only when an API provider is in
    /// play, so a CLI-only setup never touches the keychain for Ask AI or Look Up.
    private static func apiKey(for provider: ProviderID, chosen: ProviderID) -> String? {
        guard provider == chosen else { return nil }
        switch provider {
        case .openai: return AppEnvironment.current.secrets.load(account: "openai")
        case .anthropic: return AppEnvironment.current.secrets.load(account: "anthropic")
        case .claudeCLI, .codexCLI, .geminiCLI: return nil
        }
    }

    private static func resolveUsableProvider(requested: ProviderID, settings: AISettings) -> ProviderID {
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

    func undoLookup() {
        guard let undo = lookup?.undo ?? lastLookupUndo else { return }
        WordStore.undo(words: &package.words.words, undo)
        lookup = nil
        lastLookupUndo = nil
        dirty()
        showToast("Removed the lookup")
    }

    func deleteWord(id: String) {
        deleteWords(ids: [id])
    }

    func deleteSelectedWords() {
        deleteWords(ids: wordSelection)
    }

    func deleteWords(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        let removed = package.words.words.filter { ids.contains($0.id) }
        guard !removed.isEmpty else { return }
        let previous = package.words.words
        for word in removed {
            deletedWordIDs.insert(word.id)
            deletedWordNames[word.id] = word.word
        }
        package.words.words.removeAll { ids.contains($0.id) }
        wordSelection.subtract(ids)
        undoManager?.registerUndo(withTarget: self) { session in
            session.restoreWords(previous)
        }
        undoManager?.setActionName(removed.count == 1 ? "Remove Word" : "Remove Words")
        dirty()
        showToast(removed.count == 1 ? "Removed “\(removed[0].word)”" : "Removed \(removed.count) words")
    }

    private func restoreWords(_ words: [WordEntry]) {
        let previous = package.words.words
        for word in words {
            deletedWordIDs.remove(word.id)
            deletedWordNames.removeValue(forKey: word.id)
        }
        package.words.words = words
        undoManager?.registerUndo(withTarget: self) { session in
            session.restoreWords(previous)
        }
        undoManager?.setActionName("Remove Words")
        dirty()
    }

    func setLearned(id: String, learned: Bool) {
        WordStore.setLearned(words: &package.words.words, id: id, learned: learned)
        dirty()
    }

    func setLearned(ids: Set<String>, learned: Bool) {
        guard !ids.isEmpty else { return }
        for id in ids {
            WordStore.setLearned(words: &package.words.words, id: id, learned: learned)
        }
        dirty()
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
                let needsSettings: Bool
                if let aiError = error as? AIError {
                    switch aiError {
                    case .missingKey, .missingCLI: needsSettings = true
                    case .failed: needsSettings = false
                    }
                } else {
                    needsSettings = false
                }
                let message = error is CancellationError
                    ? "Stopped."
                    : ((error as? AIError)?.userMessage ?? (error as? ReaderFailure)?.message ?? error.localizedDescription)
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

    func wordsFromVault(_ entries: [VocabEntry]) {
        package.words.words = entries.map { entry in
            WordEntry(
                id: entry.readerOwned ? entry.id : "hand_\(entry.word.lowercased())",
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
            )
        }
    }

    /// Resolves a word's reading position, using its stored page/CFI when available
    /// and falling back to searching the book text for its context sentence or word.
    func resolveWordPosition(_ word: WordEntry) -> ReadingPosition? {
        let lookup = word.lookups.first
        if let lookup, (lookup.page != nil || (lookup.cfi?.isEmpty == false)) {
            let quote = lookup.sentence.isEmpty ? (lookup.quote.isEmpty ? word.word : lookup.quote) : lookup.sentence
            return ReadingPosition(page: lookup.page, cfi: lookup.cfi, section: lookup.section, quote: quote)
        }

        let targetChapter = lookup?.section.flatMap { ChapterFiles.number(in: $0) }
        let candidates = searchCandidates(for: word, lookup: lookup)

        if let pages = bookText?.pages, !pages.isEmpty {
            let chapterPages: [BookPage]
            if let targetChapter {
                chapterPages = pages.filter { page in
                    page.section.flatMap { ChapterFiles.number(in: $0) } == targetChapter
                }
            } else {
                chapterPages = []
            }
            let searchOrder = chapterPages.isEmpty ? [pages] : [chapterPages, pages]
            for scope in searchOrder {
                for candidate in candidates {
                    if let hit = findCandidate(candidate.needle, wholeWord: candidate.wholeWord, in: scope) {
                        return ReadingPosition(
                            page: hit.page.page ?? (pages.firstIndex(of: hit.page).map { $0 + 1 }),
                            section: hit.page.section ?? lookup?.section,
                            quote: hit.matchedText
                        )
                    }
                }
            }
            if let firstInChapter = chapterPages.first {
                return ReadingPosition(
                    page: firstInChapter.page,
                    section: firstInChapter.section ?? lookup?.section,
                    quote: word.word
                )
            }
        }

        if let targetChapter,
           let outlineRow = outline.first(where: { ChapterFiles.number(in: $0.title) == targetChapter }),
           (outlineRow.page != nil || outlineRow.cfi != nil) {
            return ReadingPosition(page: outlineRow.page, cfi: outlineRow.cfi, section: outlineRow.title, quote: word.word)
        }
        return nil
    }

    private func searchCandidates(for word: WordEntry, lookup: LookupEntry?) -> [(needle: String, wholeWord: Bool)] {
        var result: [(String, Bool)] = []
        if let sentence = lookup?.sentence {
            let rawParts = sentence.components(separatedBy: ";")
            for part in rawParts {
                let cleaned = part
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"“”'‘’")))
                if cleaned.count >= 4 {
                    result.append((cleaned, false))
                }
            }
        }
        let term = word.word.trimmingCharacters(in: .whitespacesAndNewlines)
        if !term.isEmpty {
            result.append((term, true))
            result.append((term, false))
        }
        return result
    }

    private func findCandidate(_ needle: String, wholeWord: Bool, in pages: [BookPage]) -> (page: BookPage, matchedText: String)? {
        let normalizedNeedle = collapseWhitespace(needle).lowercased()
        guard !normalizedNeedle.isEmpty else { return nil }
        let wholeWordRegex: NSRegularExpression?
        if wholeWord {
            let pattern = "\\b" + NSRegularExpression.escapedPattern(for: needle) + "\\b"
            wholeWordRegex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        } else {
            wholeWordRegex = nil
        }
        for page in pages {
            let raw = page.text
            if !wholeWord, let range = raw.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) {
                return (page, String(raw[range]))
            }
            if let regex = wholeWordRegex,
               let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
               let range = Range(match.range, in: raw) {
                return (page, String(raw[range]))
            }
            if !wholeWord {
                let collapsed = collapseWhitespace(raw)
                if collapsed.range(of: normalizedNeedle, options: [.caseInsensitive]) != nil {
                    return (page, needle)
                }
            }
        }
        return nil
    }

    private func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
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
