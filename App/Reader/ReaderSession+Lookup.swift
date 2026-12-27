import AppKit
import ReaderCore

extension ReaderSession {
    /// The macOS dictionary's first meaning, or nil when it has none.
    static func dictionaryMeaning(of term: String) -> String? {
        let entry = ReaderDictionaryDefinition(term)?.trimmingCharacters(in: .whitespacesAndNewlines).nativeUTF8Copy ?? ""
        guard !entry.isEmpty, !entry.hasPrefix("Error"), !entry.contains("ReaderFailure") else { return nil }
        return DictionaryEntry.firstMeaning(entry)
    }

    /// Asks the lookup provider what `term` means in `sentence`. Only that sentence is sent.
    static func meaning(
        of term: String, in sentence: String, selection: SelectionContext, title: String, section: String,
        settings base: AISettings, runner: CommandRunning
    ) async -> Result<FastLookupOutcome, AIErrorDiagnostic> {
        let env = AppEnvironment.current
        let settings = withResolvedCLIs(base)
        let directory = Paths.join(NSTemporaryDirectory(), "reader-lookup-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let requested = settings.lookupUsesDefault ? settings.defaultProvider : settings.lookupProvider
        var provider = requested
        do {
            var candidates = FastLookupRouter.shared.candidates(
                agyPath: settings.agyCLIPath, claudePath: settings.claudeCLIPath, codexPath: settings.codexCLIPath
            )
            if settings.fastLookupEnabled, let first = candidates.first {
                provider = first.provider
            } else {
                provider = resolveUsableProvider(requested: requested, settings: settings)
                candidates = candidates.filter { $0.provider == provider }
            }
            if !candidates.isEmpty {
                return .success(try FastLookupRouter.shared.lookupWithMetadata(
                    word: term, sentence: sentence, bookTitle: title, section: section, candidates: candidates,
                    workingDirectory: directory, runner: runner, timeout: 45
                ))
            }
            let started = Date()
            let router = AIRouter(
                settings: settings, openAIKey: apiKey(for: .openai, chosen: provider),
                anthropicKey: apiKey(for: .anthropic, chosen: provider), transport: env.http, runner: runner
            )
            let marker = selection.page.map { "p. \($0)" } ?? "p. 1"
            let reply = try await router.answer(
                book: BookText(title: title, pages: [BookPage(marker: marker, section: section, text: sentence, page: selection.page)]),
                focus: Focus(quote: selection.text, page: selection.page, section: selection.section, cfi: selection.cfi),
                purpose: .ask(WordLookupParser.prompt(word: term, sentence: sentence, bookTitle: title, section: section)),
                provider: provider, cliDirectory: directory, originalBookPath: nil, fs: env.fs, timeout: 45
            )
            return .success(FastLookupOutcome(
                result: WordLookupParser.parse(reply.text), provider: provider, providerLabel: provider.label,
                fallbackFrom: nil, elapsedSeconds: Date().timeIntervalSince(started)
            ))
        } catch {
            return .failure(AIErrorDiagnostic.from(error, provider: provider))
        }
    }

    /// Saves a word with its sentence. Nothing is saved until the reader keeps it.
    func keepWord(_ term: String, meaning: String, here: String, partOfSpeech: String, provider: String?, selection: SelectionContext) {
        let previous = package.words.words
        _ = WordStore.record(
            words: &package.words.words, word: term, definition: meaning,
            explanation: here.isEmpty ? nil : here, explanationProvider: here.isEmpty ? nil : provider,
            occurrence: LookupEntry(
                id: IDs.make("l"), page: selection.page, cfi: selection.cfi, section: selection.section, quote: term,
                prefix: selection.prefix, suffix: selection.suffix,
                sentence: selection.sentence.isEmpty ? selection.text : selection.sentence, date: ISO8601Clock.string()
            ),
            id: "w_\(WordStore.normalize(term))"
        )
        if !partOfSpeech.isEmpty, let index = package.words.words.firstIndex(where: { WordStore.normalize($0.word) == WordStore.normalize(term) }) {
            package.words.words[index].partOfSpeech = partOfSpeech
        }
        undoManager?.registerUndo(withTarget: self) { $0.restoreWords(previous, name: "Keep Meaning") }
        undoManager?.setActionName("Keep Meaning")
        dirty()
        publishAnnotationsChanged()
        showToast("Kept “\(term)”")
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
            session.restoreWords(previous, name: "Remove Words")
        }
        undoManager?.setActionName(removed.count == 1 ? "Remove Word" : "Remove Words")
        dirty()
        publishAnnotationsChanged()
        showToast(removed.count == 1 ? "Removed “\(removed[0].word)”" : "Removed \(removed.count) words")
    }

    private func restoreWords(_ words: [WordEntry], name: String) {
        let previous = package.words.words
        let remaining = Set(words.map(\.id))
        for word in previous where !remaining.contains(word.id) {
            deletedWordIDs.insert(word.id)
            deletedWordNames[word.id] = word.word
        }
        for word in words {
            deletedWordIDs.remove(word.id)
            deletedWordNames.removeValue(forKey: word.id)
        }
        package.words.words = words
        undoManager?.registerUndo(withTarget: self) { session in
            session.restoreWords(previous, name: name)
        }
        undoManager?.setActionName(name)
        dirty()
        publishAnnotationsChanged()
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
