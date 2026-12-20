import AppKit
import ReaderCore

enum ChapterBriefLoadState: Equatable {
    case idle
    case loading(chapterTitle: String, providerLabel: String)
    case ready(ChapterBrief, fromCache: Bool)
    case failed(chapterTitle: String, message: String)
}

enum UnpackPassageLoadState: Equatable {
    case idle
    case loading(quote: String, providerLabel: String)
    case ready(entry: UnpackCache.Entry, selection: SelectionContext, fromCache: Bool)
    case failed(quote: String, message: String)
}

enum RecallAIState: Equatable {
    case idle
    case generatingQuestion(providerLabel: String)
    case checkingAnswer(providerLabel: String)
    case feedback(String, providerLabel: String)
    case failed(String)
}

extension ReaderSession {
    // MARK: - Current Chapter / Section Context

    var currentStudyChapterTitle: String {
        let trimmed = sectionTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if page > 0 { return isPDF ? "Page \(page)" : "Section \(page)" }
        return bookURL.deletingPathExtension().lastPathComponent
    }

    var currentStudyChapterKey: String {
        ChapterBriefCache.chapterKey(section: sectionTitle, page: page)
    }

    private func relevantStudyConceptTerms() -> [String] {
        guard !concepts.isEmpty else { return [] }
        let chapterNum = ChapterFiles.number(in: sectionTitle)
        let matching = chapterNum.map { num in concepts.filter { $0.chapter == num } } ?? concepts
        let pool = matching.isEmpty ? concepts : matching
        return pool.prefix(12).map(\.title)
    }

    // MARK: - Pre-Read Chapter Brief (Cached Locally)

    func loadOrGenerateChapterBrief(forceRegenerate: Bool = false) {
        let env = AppEnvironment.current
        let title = currentStudyChapterTitle
        let key = currentStudyChapterKey
        let bookFingerprint = fingerprint

        if !forceRegenerate,
           let cached = ChapterBriefCache.load(
            caches: env.paths.caches,
            fingerprint: bookFingerprint,
            chapterKey: key,
            fs: env.fs
           ) {
            chapterBriefState = .ready(cached, fromCache: true)
            return
        }

        studyTask?.cancel()
        studyRunner.cancel()
        let activeRunner = env.makeCommandRunner()
        studyRunner = activeRunner

        let baseSettings = env.settings.load()
        self.settings = baseSettings
        let requested = effectiveAskProvider
        let conceptTerms = relevantStudyConceptTerms()
        let currentPage = page
        let currentSection = sectionTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : sectionTitle
        let originalBookPath = bookURL.path
        let existingText = bookText
        let pendingText = bookTextTask
        chapterBriefState = .loading(chapterTitle: title, providerLabel: requested.label)

        studyTask = Task.detached(priority: .userInitiated) { [weak self] in
            let tmpDir = Paths.join(NSTemporaryDirectory(), "reader-brief-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(atPath: tmpDir) }

            let resolvedBookText: BookText?
            if let existingText {
                resolvedBookText = existingText
            } else if let pendingText {
                resolvedBookText = await pendingText.value
            } else {
                resolvedBookText = nil
            }

            guard let resolvedBookText else {
                await MainActor.run {
                    self?.chapterBriefState = .failed(
                        chapterTitle: title,
                        message: "This book has no extracted text yet. Scanned PDFs without a text layer cannot generate a chapter brief."
                    )
                }
                return
            }

            let resolvedSettings = Self.withResolvedCLIs(baseSettings)
            let chosen = Self.resolveUsableProvider(requested: requested, settings: resolvedSettings)
            await MainActor.run {
                self?.chapterBriefState = .loading(chapterTitle: title, providerLabel: chosen.label)
            }

            let focus = Focus(quote: title, page: currentPage > 0 ? currentPage : nil, section: currentSection)
            let router = AIRouter(
                settings: resolvedSettings,
                openAIKey: Self.apiKey(for: .openai, chosen: chosen),
                anthropicKey: Self.apiKey(for: .anthropic, chosen: chosen),
                transport: env.http,
                runner: activeRunner
            )
            do {
                let result = try await router.answer(
                    book: resolvedBookText,
                    focus: focus,
                    purpose: .chapterBrief(chapterTitle: title, conceptTerms: conceptTerms),
                    provider: chosen,
                    cliDirectory: tmpDir,
                    originalBookPath: originalBookPath,
                    fs: env.fs,
                    timeout: 90
                )
                guard !Task.isCancelled else { return }
                let brief = ChapterBrief(
                    bookFingerprint: bookFingerprint,
                    chapterKey: key,
                    chapterTitle: title,
                    markdown: result.text.trimmingCharacters(in: .whitespacesAndNewlines),
                    providerLabel: chosen.label,
                    generatedAt: ISO8601Clock.string(from: env.clock.now())
                )
                try? ChapterBriefCache.save(brief, caches: env.paths.caches, fs: env.fs)
                await MainActor.run {
                    guard let self else { return }
                    self.chapterBriefState = .ready(brief, fromCache: false)
                }
            } catch {
                guard !Task.isCancelled else { return }
                let diagnostic = AIErrorDiagnostic.from(error, provider: chosen)
                if diagnostic.kind == .cancelled { return }
                await MainActor.run {
                    self?.chapterBriefState = .failed(chapterTitle: title, message: diagnostic.headline)
                }
            }
        }
    }

    // MARK: - 1-Key Unpack Passage (Session-Cached)

    func unpackPassage(_ selection: SelectionContext, forceRegenerate: Bool = false) {
        let trimmed = selection.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            showToast("Select a passage to unpack")
            return
        }

        if !forceRegenerate, let cached = unpackCache.entry(for: trimmed) {
            unpackState = .ready(entry: cached, selection: selection, fromCache: true)
            return
        }

        studyTask?.cancel()
        studyRunner.cancel()
        let env = AppEnvironment.current
        let activeRunner = env.makeCommandRunner()
        studyRunner = activeRunner

        let baseSettings = env.settings.load()
        self.settings = baseSettings
        let requested = effectiveAskProvider
        let originalBookPath = bookURL.path
        let existingText = bookText
        let pendingText = bookTextTask
        let fallbackTitle = bookURL.deletingPathExtension().lastPathComponent
        unpackState = .loading(quote: trimmed, providerLabel: requested.label)

        studyTask = Task.detached(priority: .userInitiated) { [weak self] in
            let tmpDir = Paths.join(NSTemporaryDirectory(), "reader-unpack-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(atPath: tmpDir) }

            let resolvedBookText: BookText
            if let existingText {
                resolvedBookText = existingText
            } else if let pendingText, let loaded = await pendingText.value {
                resolvedBookText = loaded
            } else {
                let marker = selection.page.map { "p. \($0)" } ?? "p. 1"
                resolvedBookText = BookText(
                    title: fallbackTitle,
                    pages: [BookPage(marker: marker, section: selection.section, text: trimmed, page: selection.page)]
                )
            }

            let resolvedSettings = Self.withResolvedCLIs(baseSettings)
            let chosen = Self.resolveUsableProvider(requested: requested, settings: resolvedSettings)
            await MainActor.run {
                self?.unpackState = .loading(quote: trimmed, providerLabel: chosen.label)
            }

            let focus = Focus(quote: trimmed, page: selection.page, section: selection.section, cfi: selection.cfi)
            let router = AIRouter(
                settings: resolvedSettings,
                openAIKey: Self.apiKey(for: .openai, chosen: chosen),
                anthropicKey: Self.apiKey(for: .anthropic, chosen: chosen),
                transport: env.http,
                runner: activeRunner
            )
            do {
                let result = try await router.answer(
                    book: resolvedBookText,
                    focus: focus,
                    purpose: .unpackPassage,
                    provider: chosen,
                    cliDirectory: tmpDir,
                    originalBookPath: originalBookPath,
                    fs: env.fs,
                    timeout: 60
                )
                guard !Task.isCancelled else { return }
                let entry = UnpackCache.Entry(
                    quote: trimmed,
                    markdown: result.text.trimmingCharacters(in: .whitespacesAndNewlines),
                    providerLabel: chosen.label
                )
                await MainActor.run {
                    guard let self else { return }
                    self.unpackCache.store(entry)
                    self.unpackState = .ready(entry: entry, selection: selection, fromCache: false)
                }
            } catch {
                guard !Task.isCancelled else { return }
                let diagnostic = AIErrorDiagnostic.from(error, provider: chosen)
                if diagnostic.kind == .cancelled { return }
                await MainActor.run {
                    self?.unpackState = .failed(quote: trimmed, message: diagnostic.headline)
                }
            }
        }
    }

    func saveUnpackAsNote(entry: UnpackCache.Entry, selection: SelectionContext) {
        addNote(to: selection, body: entry.markdown, ai: true, provider: entry.providerLabel)
        showToast("Saved unpacked passage as note")
    }

    // MARK: - Recall Checkpoint (Saves to Notes / Vault + Syncs)

    func generateRecallQuestion(onQuestion: @escaping @MainActor (String) -> Void) {
        studyTask?.cancel()
        studyRunner.cancel()
        let env = AppEnvironment.current
        let activeRunner = env.makeCommandRunner()
        studyRunner = activeRunner

        let baseSettings = env.settings.load()
        self.settings = baseSettings
        let requested = effectiveAskProvider
        let title = currentStudyChapterTitle
        let currentPage = page
        let currentSection = sectionTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : sectionTitle
        let existingText = bookText
        let pendingText = bookTextTask
        let originalBookPath = bookURL.path
        recallAIState = .generatingQuestion(providerLabel: requested.label)

        studyTask = Task.detached(priority: .userInitiated) { [weak self] in
            let tmpDir = Paths.join(NSTemporaryDirectory(), "reader-recall-q-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(atPath: tmpDir) }

            let resolvedBookText: BookText?
            if let existingText {
                resolvedBookText = existingText
            } else if let pendingText {
                resolvedBookText = await pendingText.value
            } else {
                resolvedBookText = nil
            }
            guard let resolvedBookText else {
                await MainActor.run {
                    self?.recallAIState = .failed("No extracted text available for an AI question — use the default prompt or write your own.")
                }
                return
            }

            let resolvedSettings = Self.withResolvedCLIs(baseSettings)
            let chosen = Self.resolveUsableProvider(requested: requested, settings: resolvedSettings)
            await MainActor.run {
                self?.recallAIState = .generatingQuestion(providerLabel: chosen.label)
            }

            let focus = Focus(quote: title, page: currentPage > 0 ? currentPage : nil, section: currentSection)
            let router = AIRouter(
                settings: resolvedSettings,
                openAIKey: Self.apiKey(for: .openai, chosen: chosen),
                anthropicKey: Self.apiKey(for: .anthropic, chosen: chosen),
                transport: env.http,
                runner: activeRunner
            )
            do {
                let result = try await router.answer(
                    book: resolvedBookText,
                    focus: focus,
                    purpose: .recallQuestion(chapterTitle: title),
                    provider: chosen,
                    cliDirectory: tmpDir,
                    originalBookPath: originalBookPath,
                    fs: env.fs,
                    timeout: 45
                )
                guard !Task.isCancelled else { return }
                let cleaned = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                await MainActor.run {
                    guard let self else { return }
                    self.recallAIState = .idle
                    if !cleaned.isEmpty {
                        onQuestion(cleaned)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                let diagnostic = AIErrorDiagnostic.from(error, provider: chosen)
                if diagnostic.kind == .cancelled { return }
                await MainActor.run {
                    self?.recallAIState = .failed(diagnostic.headline)
                }
            }
        }
    }

    func checkRecallAnswer(question: String, response: String) {
        let trimmed = response.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        studyTask?.cancel()
        studyRunner.cancel()
        let env = AppEnvironment.current
        let activeRunner = env.makeCommandRunner()
        studyRunner = activeRunner

        let baseSettings = env.settings.load()
        self.settings = baseSettings
        let requested = effectiveAskProvider
        let title = currentStudyChapterTitle
        let currentPage = page
        let currentSection = sectionTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : sectionTitle
        let existingText = bookText
        let pendingText = bookTextTask
        let originalBookPath = bookURL.path
        recallAIState = .checkingAnswer(providerLabel: requested.label)

        studyTask = Task.detached(priority: .userInitiated) { [weak self] in
            let tmpDir = Paths.join(NSTemporaryDirectory(), "reader-recall-fb-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(atPath: tmpDir) }

            let resolvedBookText: BookText?
            if let existingText {
                resolvedBookText = existingText
            } else if let pendingText {
                resolvedBookText = await pendingText.value
            } else {
                resolvedBookText = nil
            }
            guard let resolvedBookText else {
                await MainActor.run {
                    self?.recallAIState = .failed("No extracted book text available to verify against.")
                }
                return
            }

            let resolvedSettings = Self.withResolvedCLIs(baseSettings)
            let chosen = Self.resolveUsableProvider(requested: requested, settings: resolvedSettings)
            await MainActor.run {
                self?.recallAIState = .checkingAnswer(providerLabel: chosen.label)
            }

            let focus = Focus(quote: title, page: currentPage > 0 ? currentPage : nil, section: currentSection)
            let router = AIRouter(
                settings: resolvedSettings,
                openAIKey: Self.apiKey(for: .openai, chosen: chosen),
                anthropicKey: Self.apiKey(for: .anthropic, chosen: chosen),
                transport: env.http,
                runner: activeRunner
            )
            do {
                let result = try await router.answer(
                    book: resolvedBookText,
                    focus: focus,
                    purpose: .recallFeedback(question: question, userAnswer: trimmed),
                    provider: chosen,
                    cliDirectory: tmpDir,
                    originalBookPath: originalBookPath,
                    fs: env.fs,
                    timeout: 60
                )
                guard !Task.isCancelled else { return }
                let feedback = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                await MainActor.run {
                    self?.recallAIState = .feedback(feedback, providerLabel: chosen.label)
                }
            } catch {
                guard !Task.isCancelled else { return }
                let diagnostic = AIErrorDiagnostic.from(error, provider: chosen)
                if diagnostic.kind == .cancelled { return }
                await MainActor.run {
                    self?.recallAIState = .failed(diagnostic.headline)
                }
            }
        }
    }

    @discardableResult
    func saveRecallCheckpoint(prompt: String, response: String, feedback: String?) -> Bool {
        let trimmed = response.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let title = currentStudyChapterTitle
        let entry = RecallCheckpointEntry(
            prompt: prompt,
            response: trimmed,
            feedback: feedback,
            sectionTitle: title,
            page: page > 0 ? page : nil
        )
        let body = entry.formattedNoteBody()
        let now = ISO8601Clock.string()

        if let selection, !selection.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            addNote(to: selection, body: body, ai: false, provider: nil)
        } else {
            let note = NoteEntry(
                id: IDs.make("n"),
                page: page > 0 ? page : nil,
                cfi: nil,
                quote: "Recall — \(title)",
                section: sectionTitle.isEmpty ? title : sectionTitle,
                created: now,
                updated: now,
                ai: false,
                provider: nil,
                scope: "page",
                body: body
            )
            editAnnotations("Recall Checkpoint") {
                package.notes.notes.append(note)
            }
        }

        if usesVault, let bookFolder {
            let chapter = ChapterFiles.number(in: sectionTitle)
            let nearby = ConceptsFile.suggested(passage: trimmed, concepts: concepts, chapter: chapter)
            let env = AppEnvironment.current
            let calendar = Calendar(identifier: .gregorian)
            let parts = calendar.dateComponents([.year, .month, .day], from: env.clock.now())
            let day = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
            let event = RecallCheckpointEvent(
                bookID: Paths.name(bookFolder),
                chapter: chapter,
                conceptIDs: nearby.map(\.id),
                responseCharacterCount: trimmed.count,
                date: day,
                eventID: "reader-recall-\(UUID().uuidString.lowercased())"
            )
            let path = Paths.join(bookFolder, "learning/events.jsonl")
            do {
                vaultBridge?.holdOwnVaultWrite()
                try env.fs.createDirectory(Paths.parent(path))
                let existing = env.fs.exists(path) ? try env.fs.readString(path) : ""
                let separator = existing.isEmpty || existing.hasSuffix("\n") ? "" : "\n"
                try env.fs.writeString(path, existing + separator + event.jsonLine() + "\n")
            } catch {
                showToast("Saved the note, but couldn’t log the recall event")
                return true
            }
        }

        showToast("Saved recall checkpoint to notes")
        return true
    }

    func cancelStudyTasks() {
        studyTask?.cancel()
        studyTask = nil
        studyRunner.cancel()
    }
}
