import Foundation
import ReaderCore

extension LearningController {
    // MARK: - Moment 2: Honest Check

    func openHonestCheck(
        focus: SelectionContext?,
        noteID: String? = nil,
        initialDraft: String? = nil,
        initialQuestion: String? = nil
    ) {
        guard let session else { return }
        honestCheckFocus = focus ?? session.selection
        honestCheckNoteID = noteID
        let saved = state.drafts[currentDraftKey]
        if let initialDraft {
            honestCheckDraft = initialDraft
            honestCheckRestoredFromDraft = false
        } else if let saved {
            honestCheckDraft = saved.body
            honestCheckQuestion = saved.question
            honestCheckRestoredFromDraft = true
        } else if let noteID, let existing = session.notes.first(where: { $0.id == noteID }) {
            honestCheckDraft = existing.body
            honestCheckQuestion = existing.extras["question"]?.string ?? ""
            honestCheckRestoredFromDraft = false
        } else {
            honestCheckDraft = ""
            honestCheckQuestion = initialQuestion ?? ""
            honestCheckRestoredFromDraft = false
        }
        if let initialQuestion { honestCheckQuestion = initialQuestion }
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
            honestCheckPhase = .pausedOffline("AI Check paused — no provider configured or reachable. Your draft is saved under Unfinished.")
            localCompareOpen = true
            return
        }

        checkGeneration += 1
        let generation = checkGeneration
        checkTask?.cancel()
        checkRunner?.cancel()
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
                            guard let self, self.checkGeneration == generation else { return }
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
        honestCheckRestoredFromDraft = false
        clearEvidenceReturn(kind: .honestCheck)
        saveState()
        session.showToast("Kept your note")
    }

    // MARK: - Moment 3: Chapter Wrap

    func startChapterWrap() {
        guard let session else { return }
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
        let chapterNotes = chapterWrapLocalNotes
        if wrapSelectedChapterNoteID == nil { wrapSelectedChapterNoteID = chapterNotes.first?.id }
        if wrapSelectedOtherNoteID == nil { wrapSelectedOtherNoteID = crossBookNotes.first?.id }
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

        wrapGeneration += 1
        let generation = wrapGeneration
        wrapTask?.cancel()
        wrapRunner?.cancel()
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
                            guard let self, self.wrapGeneration == generation else { return }
                            self.wrapPhase = stage == .listingClaims ? .listingClaims : .readingRecall
                        }
                    }
                )
                await MainActor.run {
                    guard let self, self.wrapGeneration == generation else { return }
                    self.wrapGaps = gaps
                    self.wrapLastCheckedDraft = recall
                    self.wrapPhase = .done
                    self.wrapStep = .check
                    var record = self.state.chapterWraps[key] ?? ChapterWrapRecord(chapterKey: key, chapterTitle: title)
                    record.recallDraft = recall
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
                    self.wrapStep = .check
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

    var pairQuestion: String {
        guard let localNote = chapterWrapLocalNotes.first(where: { $0.id == wrapSelectedChapterNoteID }) else {
            return "Where do these two notes agree, and where do they pull apart?"
        }
        let otherTitle = crossBookNotes.first(where: { $0.id == wrapSelectedOtherNoteID })?.bookTitle
        if let otherTitle {
            return "Where do this note and your note from \(otherTitle) agree, and where do they pull apart?"
        }
        let trimmed = localNote.quote.prefix(40)
        return "How does “\(trimmed)” refine or challenge the other note?"
    }

    func saveSynthesisConnection() {
        guard let session else { return }
        let body = wrapSynthesisDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty,
              let localNote = chapterWrapLocalNotes.first(where: { $0.id == wrapSelectedChapterNoteID }) else { return }
        let bookTitle = session.bookURL.deletingPathExtension().lastPathComponent
        let localRef = SynthesisLinkRef(
            bookFingerprint: session.fingerprint,
            bookTitle: bookTitle,
            bookPath: session.bookURL.path,
            noteID: localNote.id,
            noteExcerpt: String(localNote.body.prefix(120))
        )
        var linkedRefs = [localRef]
        var linkIDs = [localNote.id]
        if let other = crossBookNotes.first(where: { $0.id == wrapSelectedOtherNoteID }) {
            linkedRefs.append(SynthesisLinkRef(
                bookFingerprint: other.bookFingerprint,
                bookTitle: other.bookTitle,
                bookPath: other.bookPath,
                noteID: other.note.id,
                noteExcerpt: String(other.note.body.prefix(120))
            ))
            linkIDs.append(other.note.id)
        } else if let secondLocal = chapterWrapLocalNotes.first(where: { $0.id != localNote.id }) {
            linkedRefs.append(SynthesisLinkRef(
                bookFingerprint: session.fingerprint,
                bookTitle: bookTitle,
                bookPath: session.bookURL.path,
                noteID: secondLocal.id,
                noteExcerpt: String(secondLocal.body.prefix(120))
            ))
            linkIDs.append(secondLocal.id)
        }

        let now = ISO8601Clock.string()
        let synID = IDs.make("s")
        let question = pairQuestion
        session.editAnnotations("Save Connection") {
            let note = NoteEntry(
                id: synID,
                page: localNote.page ?? session.page,
                quote: localNote.quote,
                section: wrapChapterTitle,
                created: now,
                updated: now,
                ai: false,
                scope: "synthesis",
                body: body,
                extras: [
                    "learningKind": .string("synthesis"),
                    "question": .string(question),
                    "links": .array(linkIDs.map(JSONValue.string)),
                ]
            )
            session.package.notes.notes.insert(note, at: 0)
        }
        state.synthesisLinks[synID] = linkedRefs
        for ref in linkedRefs where ref.bookFingerprint == session.fingerprint {
            var existing = state.synthesisLinks[ref.noteID] ?? []
            existing.append(SynthesisLinkRef(
                bookFingerprint: session.fingerprint,
                bookTitle: bookTitle,
                bookPath: session.bookURL.path,
                noteID: synID,
                noteExcerpt: String(body.prefix(120))
            ))
            state.synthesisLinks[ref.noteID] = existing
        }
        wrapSavedSynthesisID = synID
        wrapSynthesisDraft = ""
        var record = state.chapterWraps[wrapChapterKey] ?? ChapterWrapRecord(chapterKey: wrapChapterKey, chapterTitle: wrapChapterTitle)
        record.synthesisNoteID = synID
        record.updatedAt = AppEnvironment.current.clock.now().timeIntervalSince1970
        state.chapterWraps[wrapChapterKey] = record
        saveState()
        session.showToast("Saved with both links")
    }
}
