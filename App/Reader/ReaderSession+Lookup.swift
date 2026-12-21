import AppKit
import ReaderCore

extension ReaderSession {
    func lookUp() {
        guard let selection else { return }
        let word = selection.text.split(whereSeparator: { !$0.isLetter && $0 != "'" && $0 != "’" && $0 != "-" }).first.map(String.init) ?? selection.text
        let term = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        performLookUp(term: term, selection: selection, recordOccurrence: true, forceRefresh: false)
    }

    func retryLookup() {
        guard let term = lastLookupTerm, let selection = lastLookupSelection ?? self.selection else { return }
        performLookUp(term: term, selection: selection, recordOccurrence: false, forceRefresh: true)
    }

    func refreshLookup() {
        retryLookup()
    }

    func handoffLookupToAskAI() {
        guard let lookup else { return }
        let anchor = lastLookupSelection ?? selection
        let prompt = "How is “\(lookup.word)” used in this passage?"
        dismissLookup()
        openAskAI(prefill: prompt, pinSelection: anchor)
    }

    func dismissLookup() {
        lookupGeneration += 1
        lookupRunner.cancel()
        lookup = nil
    }

    private func performLookUp(term: String, selection: SelectionContext, recordOccurrence: Bool, forceRefresh: Bool) {
        let rawDefinition = ReaderDictionaryDefinition(term)?.trimmingCharacters(in: .whitespacesAndNewlines).nativeUTF8Copy ?? ""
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

        // 0ms instant cached recall when this word already has an AI explanation saved.
        if !forceRefresh,
           let existing,
           let cachedExplanation = existing.explanation?.trimmingCharacters(in: .whitespacesAndNewlines),
           !cachedExplanation.isEmpty,
           !existingDef.isEmpty {
            let previousSentence = existing.lookups.first?.sentence.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let currentSentence = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
            let differs = !previousSentence.isEmpty && !currentSentence.isEmpty && previousSentence != currentSentence
            let savedProvider = existing.explanationProvider ?? "Saved"
            lookup = LookupPresentation(
                word: normalized,
                partOfSpeech: existing.partOfSpeech ?? "",
                sentence: sentence,
                location: locationLabel(selection),
                providerLabel: "Saved · \(savedProvider)",
                undo: undo,
                status: .cached(
                    definition: existingDef,
                    explanation: cachedExplanation,
                    providerLabel: savedProvider,
                    sentenceDiffers: differs
                )
            )
            presentLookup()
            return
        }

        // Opening a dictionary card is a local action. Only an explicit request
        // for context should run a provider or send an excerpt.
        if !forceRefresh {
            lookup = LookupPresentation(
                word: normalized, partOfSpeech: existing?.partOfSpeech ?? "",
                sentence: sentence, location: locationLabel(selection),
                providerLabel: !existingDef.isEmpty ? "Saved" : "Dictionary",
                undo: undo, status: .dictionary(definition: initialDef)
            )
            presentLookup()
            return
        }

        let env = AppEnvironment.current
        let activeRunner = env.makeCommandRunner()
        lookupRunner = activeRunner

        let currentSettings = env.settings.load()
        self.settings = currentSettings
        let cachedCandidates = FastLookupRouter.shared.candidates(
            agyPath: currentSettings.agyCLIPath,
            claudePath: currentSettings.claudeCLIPath,
            codexPath: currentSettings.codexCLIPath
        )
        let initialProviderLabel: String
        if currentSettings.fastLookupEnabled {
            initialProviderLabel = cachedCandidates.first?.label
                ?? (currentSettings.lookupUsesDefault ? currentSettings.defaultProvider.label : currentSettings.lookupProvider.label)
        } else {
            let chosen = currentSettings.lookupUsesDefault ? currentSettings.defaultProvider : currentSettings.lookupProvider
            initialProviderLabel = chosen.label
        }

        let preliminary = (dictDefinition ?? initialDef).trimmingCharacters(in: .whitespacesAndNewlines)
        let startedAt = Date()
        lookup = LookupPresentation(
            word: normalized,
            partOfSpeech: existing?.partOfSpeech ?? "",
            sentence: sentence,
            location: locationLabel(selection),
            providerLabel: initialProviderLabel,
            undo: undo,
            status: .loading(
                providerLabel: initialProviderLabel,
                startedAt: startedAt,
                preliminaryDefinition: preliminary.isEmpty ? nil : preliminary
            )
        )
        presentLookup()

        let bookTitle = bookURL.deletingPathExtension().lastPathComponent
        let section = selection.section ?? sectionTitle

        Task.detached(priority: .userInitiated) { [weak self] in
            let resolvedSettings = Self.withResolvedCLIs(currentSettings)
            let tmpDir = Paths.join(NSTemporaryDirectory(), "reader-lookup-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(atPath: tmpDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(atPath: tmpDir) }

            var attemptedProvider: ProviderID = resolvedSettings.lookupUsesDefault ? resolvedSettings.defaultProvider : resolvedSettings.lookupProvider
            do {
                let outcome: FastLookupOutcome
                let fastCandidates = FastLookupRouter.shared.candidates(
                    agyPath: resolvedSettings.agyCLIPath,
                    claudePath: resolvedSettings.claudeCLIPath,
                    codexPath: resolvedSettings.codexCLIPath
                )

                if resolvedSettings.fastLookupEnabled && !fastCandidates.isEmpty {
                    attemptedProvider = fastCandidates.first?.provider ?? attemptedProvider
                    outcome = try FastLookupRouter.shared.lookupWithMetadata(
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
                    attemptedProvider = chosen
                    if chosen.isCLI, !fastCandidates.isEmpty,
                       let match = fastCandidates.first(where: { $0.provider == chosen }) {
                        outcome = try FastLookupRouter.shared.lookupWithMetadata(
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
                        // Never send the whole book for a single-word Look Up — synthesize a 1-page passage context.
                        let prompt = WordLookupParser.prompt(word: term, sentence: sentence, bookTitle: bookTitle, section: section)
                        let marker = selection.page.map { "p. \($0)" } ?? "p. 1"
                        let syntheticBook = BookText(
                            title: bookTitle,
                            pages: [BookPage(marker: marker, section: section, text: sentence, page: selection.page)]
                        )
                        let focus = Focus(quote: selection.text, page: selection.page, section: selection.section, cfi: selection.cfi)
                        let router = AIRouter(
                            settings: resolvedSettings,
                            openAIKey: Self.apiKey(for: .openai, chosen: chosen),
                            anthropicKey: Self.apiKey(for: .anthropic, chosen: chosen),
                            transport: env.http,
                            runner: activeRunner
                        )
                        let aiResult = try await router.answer(
                            book: syntheticBook,
                            focus: focus,
                            purpose: .ask(prompt),
                            provider: chosen,
                            cliDirectory: tmpDir,
                            originalBookPath: nil,
                            fs: env.fs,
                            timeout: 45
                        )
                        outcome = FastLookupOutcome(
                            result: WordLookupParser.parse(aiResult.text),
                            provider: chosen,
                            providerLabel: chosen.label,
                            fallbackFrom: nil,
                            elapsedSeconds: Date().timeIntervalSince(startedAt)
                        )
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
                    self.lookup?.status = .ready(
                        definition: finalDefinition,
                        explanation: parsed.inContext,
                        providerLabel: outcome.providerLabel,
                        fallbackFrom: outcome.fallbackFrom
                    )
                }
            } catch {
                let diagnostic = AIErrorDiagnostic.from(error, provider: attemptedProvider)
                if diagnostic.kind == .cancelled { return }
                await MainActor.run {
                    guard let self, self.lookupGeneration == generation else { return }
                    if diagnostic.needsSettings { self.aiSetup = diagnostic.userMessage }
                    self.lookup?.status = .failed(
                        diagnostic: diagnostic,
                        fallbackDefinition: preliminary.isEmpty ? nil : preliminary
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
