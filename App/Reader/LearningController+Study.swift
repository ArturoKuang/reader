import Foundation
import ReaderCore

extension LearningController {
    // MARK: - Moment 2: Honest Check

    func cancelHonestCheck() {
        checkGeneration &+= 1
        checkTask?.cancel()
        checkRunner?.cancel()
        checkTask = nil
        checkRunner = nil
    }

    func openHonestCheck(
        focus: SelectionContext?,
        noteID: String? = nil,
        initialDraft: String? = nil,
        initialQuestion: String? = nil,
        draftID: String? = nil
    ) {
        guard let session else { return }
        cancelHonestCheck()
        clearEvidenceReturn(kind: .honestCheck)
        honestCheckFocus = focus ?? session.selection
        honestCheckNoteID = noteID
        honestCheckDraftID = draftID
        let saved = state.drafts[currentDraftKey]
        // Bringing a new guess or recall to a passage with another unfinished
        // answer must leave the earlier answer available in Unfinished.
        if draftID == nil, let saved, let initialDraft,
           saved.body != initialDraft || (initialQuestion != nil && initialQuestion != saved.question) {
            honestCheckDraftID = "passage:\(IDs.make("d"))"
        }
        let existing = noteID.flatMap { id in session.notes.first(where: { $0.id == id }) }
        honestCheckDraft = initialDraft ?? saved?.body ?? existing?.body ?? ""
        honestCheckQuestion = initialQuestion ?? saved?.question ?? existing?.extras["question"]?.string ?? ""
        honestCheckRestoredFromDraft = initialDraft == nil && saved != nil
        honestCheckPhase = .idle
        localCompareOpen = false
        checkedLocalClauses = []
        honestCheckFocusToken &+= 1
        studyMode = .honestCheck
        session.show(tab: .study, forceOpen: true)
    }

    func runHonestCheck() {
        guard let session else { return }
        let draft = honestCheckDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.isEmpty else { return }
        stashHonestCheckDraft()
        clearEvidenceReturn(kind: .honestCheck)
        guard let focusCtx = honestCheckFocus ?? session.selection,
              !focusCtx.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            honestCheckPhase = .pausedOffline("Select a passage in the book to check your wording against it.")
            localCompareOpen = true
            return
        }
        guard let bookText = session.bookText else {
            honestCheckPhase = .pausedOffline("Book text is still extracting. Compare with the passage yourself for now.")
            localCompareOpen = true
            return
        }
        let env = AppEnvironment.current
        let settings = ReaderSession.withResolvedCLIs(env.settings.load())
        let provider = ReaderSession.resolveUsableProvider(requested: session.effectiveAskProvider, settings: settings)
        guard ReaderSession.isProviderUsable(provider, settings: settings) else {
            honestCheckPhase = .pausedOffline("AI check paused. No provider is available.")
            localCompareOpen = true
            return
        }

        cancelHonestCheck()
        let generation = checkGeneration
        let runnerInstance = env.makeCommandRunner()
        checkRunner = runnerInstance
        honestCheckPhase = .listingClaims
        localCompareOpen = false

        let focus = Focus(quote: focusCtx.text, page: focusCtx.page, section: focusCtx.section, cfi: focusCtx.cfi)
        let bookPath = session.bookURL.path
        let now = env.clock.now().timeIntervalSince1970
        let dir = Paths.join(NSTemporaryDirectory(), "reader-honest-\(UUID().uuidString)")

        checkTask = Task.detached(priority: .userInitiated) { [weak self] in
            defer { try? FileManager.default.removeItem(atPath: dir) }
            let router = AIRouter(
                settings: settings,
                openAIKey: ReaderSession.apiKey(for: .openai, chosen: provider),
                anthropicKey: ReaderSession.apiKey(for: .anthropic, chosen: provider),
                transport: env.http,
                runner: runnerInstance
            )
            let learningRunner = LearningAIRunner(router: router)
            do {
                let result = try await learningRunner.runHonestCheck(
                    book: bookText,
                    focus: focus,
                    draft: draft,
                    provider: provider,
                    cliDirectory: dir,
                    originalBookPath: bookPath,
                    fs: env.fs,
                    now: now,
                    onStage: { stage in
                        Task { @MainActor [weak self] in
                            guard let self, self.checkGeneration == generation, self.honestCheckPhase.isBusy else { return }
                            self.honestCheckPhase = stage == .listingClaims ? .listingClaims : .readingDraft
                        }
                    }
                )
                await MainActor.run {
                    guard let self, self.checkGeneration == generation else { return }
                    self.honestCheckPhase = .done(result)
                }
            } catch {
                await MainActor.run {
                    guard let self, self.checkGeneration == generation else { return }
                    self.honestCheckPhase = .pausedOffline("AI Check paused (\(error.localizedDescription)). Your draft stays saved here.")
                    self.localCompareOpen = true
                }
            }
        }
    }

    func keepHonestCheckDraft() {
        guard let session else { return }
        let body = honestCheckDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        let now = ISO8601Clock.string()
        let key = currentDraftKey
        let q = honestCheckQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        if let existingID = honestCheckNoteID,
           session.notes.contains(where: { $0.id == existingID }) {
            session.editAnnotations("Update Note") {
                AnnotationEdit.updateNoteBody(id: existingID, body: body, now: now, package: &session.package)
                if let idx = session.package.notes.notes.firstIndex(where: { $0.id == existingID }) {
                    session.package.notes.notes[idx].ai = false
                    session.package.notes.notes[idx].provider = nil
                    session.package.notes.notes[idx].extras["question"] = q.isEmpty ? nil : .string(q)
                }
            }
        } else {
            let focus = honestCheckFocus ?? session.selection
            let anchor = AnnotationAnchor(
                text: focus?.text ?? (session.sectionTitle.isEmpty ? "Page \(session.page)" : session.sectionTitle),
                page: focus?.page ?? session.page,
                cfi: focus?.cfi,
                section: focus?.section ?? session.sectionTitle,
                prefix: focus?.prefix ?? "",
                suffix: focus?.suffix ?? "",
                rects: focus?.rects ?? []
            )
            session.editAnnotations("Add Note") {
                let id = IDs.make("h")
                let created = AnnotationEdit.addNote(
                    toSelection: anchor,
                    color: session.package.state.lastHighlightColor,
                    highlightID: focus == nil ? nil : id,
                    noteID: id,
                    now: now,
                    package: &session.package
                )
                if let noteID = created.note?.id,
                   let idx = session.package.notes.notes.firstIndex(where: { $0.id == noteID }) {
                    session.package.notes.notes[idx].body = body
                    session.package.notes.notes[idx].ai = false
                    session.package.notes.notes[idx].provider = nil
                    if !q.isEmpty {
                        session.package.notes.notes[idx].extras["question"] = .string(q)
                    }
                    self.honestCheckNoteID = noteID
                }
            }
        }
        state.drafts.removeValue(forKey: key)
        honestCheckDraftID = nil
        honestCheckRestoredFromDraft = false
        clearEvidenceReturn(kind: .honestCheck)
        saveState()
        session.showToast("Kept your note")
    }

    // MARK: - Moment 3: Chapter Wrap

    func startChapterWrap() {
        guard let session else { return }
        cancelChapterCheck()
        let title = session.sectionTitle.isEmpty ? "Page \(session.page)" : session.sectionTitle
        let key = "ch:\(title.lowercased().replacingOccurrences(of: " ", with: "-"))"
        wrapChapterKey = key
        wrapChapterTitle = title
        if let record = state.chapterWraps[key] {
            wrapRecallDraft = record.recallDraft
            wrapGaps = record.gaps
            wrapLastCheckedDraft = record.lastCheckedDraft
            wrapSavedNoteID = record.savedNoteID
            wrapSavedSynthesisID = record.synthesisNoteID
        } else {
            wrapRecallDraft = ""
            wrapGaps = []
            wrapLastCheckedDraft = nil
            wrapSavedNoteID = nil
            wrapSavedSynthesisID = nil
        }
        wrapOmittedHighlights = LearningTextAnalyzer.omittedHighlights(recall: wrapRecallDraft, highlights: session.highlights)
        wrapPhase = .idle
        wrapStep = .recall
        wrapFocusToken &+= 1
        refreshCrossBookNotes()
        selectChapterPair()
        studyMode = .chapterWrap
        session.show(tab: .study, forceOpen: true)
    }

    var chapterWrapLocalNotes: [NoteEntry] {
        guard let session else { return [] }
        return session.notes.filter {
            !$0.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.scope != "synthesis"
        }
    }

    func updateWrapRecall(_ text: String) {
        wrapRecallDraft = text
        var record = state.chapterWraps[wrapChapterKey] ?? ChapterWrapRecord(chapterKey: wrapChapterKey, chapterTitle: wrapChapterTitle)
        record.recallDraft = text
        record.updatedAt = AppEnvironment.current.clock.now().timeIntervalSince1970
        state.chapterWraps[wrapChapterKey] = record
        saveState()
    }

    private func cancelChapterCheck() {
        wrapGeneration &+= 1
        wrapTask?.cancel()
        wrapRunner?.cancel()
    }

    func runChapterGapCheck() {
        guard let session else { return }
        let recall = wrapRecallDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !recall.isEmpty else { return }
        wrapOmittedHighlights = LearningTextAnalyzer.omittedHighlights(recall: recall, highlights: session.highlights)
        guard let bookText = session.bookText else {
            wrapPhase = .pausedOffline("Book text isn't ready yet. Compare with the chapter manually.")
            wrapStep = .check
            return
        }
        let matchingPages = bookText.pages.filter { $0.section == wrapChapterTitle }
        let chapterPages = matchingPages.isEmpty ? Array(bookText.pages.prefix(4)) : matchingPages
        let chapterText = chapterPages.map(\.text).joined(separator: "\n\n")
        let env = AppEnvironment.current
        let settings = ReaderSession.withResolvedCLIs(env.settings.load())
        let provider = ReaderSession.resolveUsableProvider(requested: session.effectiveAskProvider, settings: settings)
        guard ReaderSession.isProviderUsable(provider, settings: settings) else {
            wrapPhase = .pausedOffline("AI Gap Check paused. Your recall stays saved here.")
            wrapStep = .check
            return
        }

        cancelChapterCheck()
        let generation = wrapGeneration
        let startingStep = wrapStep
        let runnerInstance = env.makeCommandRunner()
        wrapRunner = runnerInstance
        wrapPhase = .listingClaims

        let highlights = session.highlights
        let notes = session.notes
        let title = wrapChapterTitle
        let key = wrapChapterKey
        let bookPath = session.bookURL.path
        let dir = Paths.join(NSTemporaryDirectory(), "reader-wrap-\(UUID().uuidString)")

        wrapTask = Task.detached(priority: .userInitiated) { [weak self] in
            defer { try? FileManager.default.removeItem(atPath: dir) }
            let router = AIRouter(
                settings: settings,
                openAIKey: ReaderSession.apiKey(for: .openai, chosen: provider),
                anthropicKey: ReaderSession.apiKey(for: .anthropic, chosen: provider),
                transport: env.http,
                runner: runnerInstance
            )
            let learningRunner = LearningAIRunner(router: router)
            do {
                let gaps = try await learningRunner.runChapterGapCheck(
                    book: bookText,
                    chapterTitle: title,
                    chapterText: chapterText,
                    recall: recall,
                    highlights: highlights,
                    notes: notes,
                    provider: provider,
                    cliDirectory: dir,
                    originalBookPath: bookPath,
                    fs: env.fs,
                    onStage: { stage in
                        Task { @MainActor [weak self] in
                            guard let self, self.wrapGeneration == generation, self.wrapPhase.isBusy else { return }
                            self.wrapPhase = stage == .listingClaims ? .listingClaims : .readingRecall
                        }
                    }
                )
                await MainActor.run {
                    guard let self, self.wrapGeneration == generation else { return }
                    self.wrapGaps = gaps
                    self.wrapLastCheckedDraft = recall
                    self.wrapPhase = .done
                    if self.wrapStep == startingStep { self.wrapStep = .check }
                    var record = self.state.chapterWraps[key] ?? ChapterWrapRecord(chapterKey: key, chapterTitle: title)
                    // Edits in Compare can continue while the earlier recall is checked.
                    record.recallDraft = self.wrapRecallDraft
                    record.lastCheckedDraft = recall
                    record.gaps = gaps
                    record.updatedAt = env.clock.now().timeIntervalSince1970
                    self.state.chapterWraps[key] = record
                    self.saveState()
                }
            } catch {
                await MainActor.run {
                    guard let self, self.wrapGeneration == generation else { return }
                    self.wrapPhase = .pausedOffline("AI Gap Check paused (\(error.localizedDescription)). Your recall stays saved.")
                    if self.wrapStep == startingStep { self.wrapStep = .check }
                }
            }
        }
    }

    func saveChapterRecall() {
        guard let session else { return }
        let body = wrapRecallDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        let now = ISO8601Clock.string()
        var savedID = wrapSavedNoteID
        session.editAnnotations("Save Chapter Recall") {
            if let existingID = savedID, session.package.notes.notes.contains(where: { $0.id == existingID }) {
                AnnotationEdit.updateNoteBody(id: existingID, body: body, now: now, package: &session.package)
            } else {
                let id = IDs.make("n")
                let note = NoteEntry(
                    id: id,
                    page: session.page,
                    quote: wrapChapterTitle,
                    section: wrapChapterTitle,
                    created: now,
                    updated: now,
                    ai: false,
                    scope: "chapter",
                    body: body,
                    extras: [
                        "learningKind": .string("chapter_recall"),
                        "chapterKey": .string(wrapChapterKey),
                    ]
                )
                session.package.notes.notes.append(note)
                savedID = id
            }
        }
        wrapSavedNoteID = savedID
        var record = state.chapterWraps[wrapChapterKey] ?? ChapterWrapRecord(chapterKey: wrapChapterKey, chapterTitle: wrapChapterTitle)
        record.recallDraft = body
        record.savedNoteID = savedID
        record.updatedAt = AppEnvironment.current.clock.now().timeIntervalSince1970
        state.chapterWraps[wrapChapterKey] = record
        saveState()
        session.showToast("Recall saved in Notes")
    }
}
