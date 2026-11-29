import AppKit
import ReaderCore

extension ReaderSession {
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
        let existingDef = existing.map(WordStore.effectiveDefinition(for:)) ?? ""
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
                let needsSettings = (error as? AIError)?.needsSettings ?? false
                let message = AIError.displayMessage(for: error)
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

    func wordsFromVault(_ entries: [VocabEntry]) {
        package.words.words = WordStore.fromVault(entries)
    }

    func resolveWordPosition(_ word: WordEntry) -> ReadingPosition? {
        WordPositionResolver.resolve(word, bookText: bookText, outline: outline)
    }
}
