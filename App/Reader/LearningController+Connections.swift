import Foundation
import ReaderCore

/// The same two notes drive the previews, draft and links saved to disk.
struct ChapterNotePair {
    let first: CrossBookNote
    let second: CrossBookNote
    let firstOptions: [CrossBookNote]
    let secondOptions: [CrossBookNote]

    var draftKey: String { Self.key(first: first, second: second) }

    static func key(first: CrossBookNote, second: CrossBookNote) -> String {
        // The current book owns the draft. Prefix the local ID with its
        // length because an imported note ID can itself contain a colon.
        "synthesis:\(first.note.id.utf8.count):\(first.note.id):\(second.id)"
    }
}

extension LearningController {
    private var localChoices: [CrossBookNote] {
        guard let session else { return [] }
        let title = session.bookURL.deletingPathExtension().lastPathComponent
        return chapterWrapLocalNotes.map {
            CrossBookNote(
                bookFingerprint: session.fingerprint,
                bookTitle: title,
                bookPath: session.bookURL.path,
                sidecarPath: session.directory,
                vaultBookFolder: session.bookFolder,
                note: $0
            )
        }
    }

    private var otherChoices: [CrossBookNote] {
        crossBookNotes.filter { $0.note.scope != "synthesis" }
    }

    var chapterPair: ChapterNotePair? {
        let local = localChoices
        guard let first = local.first(where: { $0.note.id == wrapSelectedChapterNoteID }) ?? local.first else { return nil }
        let others = otherChoices + local.filter { $0.id != first.id }
        guard let second = others.first(where: { $0.id == wrapSelectedOtherNoteID }) ?? others.first else { return nil }
        return ChapterNotePair(first: first, second: second, firstOptions: local, secondOptions: others)
    }

    func selectChapterPair() {
        // A different pair may have been saved in this window since the
        // last draft. Resume the newest draft whose two sources still exist.
        let pending = state.drafts.values
            .filter { $0.kind == .synthesis && $0.section == wrapChapterTitle }
            .sorted { $0.updatedAt > $1.updatedAt }
        let current = chapterPair
        wrapSelectedChapterNoteID = current?.first.note.id
        wrapSelectedOtherNoteID = current?.second.id
        guard !pending.isEmpty else { return }
        let local = localChoices
        let choices = otherChoices + local
        for draft in pending {
            guard let first = local.first(where: { $0.note.id == draft.noteID }),
                  let second = choices.first(where: {
                      $0.id != first.id && ChapterNotePair.key(first: first, second: $0) == draft.id
                  }) else { continue }
            wrapSelectedChapterNoteID = first.note.id
            wrapSelectedOtherNoteID = second.id
            wrapSavedSynthesisID = nil
            return
        }
    }

    var wrapSynthesisDraft: String {
        get {
            guard let pair = chapterPair else { return "" }
            return state.drafts[pair.draftKey]?.body ?? ""
        }
        set {
            guard let pair = chapterPair else { return }
            updateConnectionDraft(newValue, for: pair)
        }
    }

    func updateConnectionDraft(_ text: String, for pair: ChapterNotePair) {
        let key = pair.draftKey
        if text.isEmpty {
            state.drafts.removeValue(forKey: key)
        } else {
            state.drafts[key] = UnfinishedDraft(
                id: key,
                kind: .synthesis,
                body: text,
                section: wrapChapterTitle,
                noteID: pair.first.note.id,
                updatedAt: AppEnvironment.current.clock.now().timeIntervalSince1970
            )
        }
        saveState()
    }

    var pairQuestion: String {
        "Where do these notes agree? Where do they differ?"
    }

    func saveSynthesisConnection() {
        guard let session, let pair = chapterPair else { return }
        let body = state.drafts[pair.draftKey]?.body.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !body.isEmpty else { return }
        let localNote = pair.first.note
        let linkedRefs = [pair.first, pair.second].map { item in
            SynthesisLinkRef(
                bookFingerprint: item.bookFingerprint,
                bookTitle: item.bookTitle,
                bookPath: item.bookPath,
                noteID: item.note.id,
                noteExcerpt: String(item.note.body.prefix(120))
            )
        }
        let linkIDs = linkedRefs.map(\.noteID)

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
                bookTitle: pair.first.bookTitle,
                bookPath: session.bookURL.path,
                noteID: synID,
                noteExcerpt: String(body.prefix(120))
            ))
            state.synthesisLinks[ref.noteID] = existing
        }
        wrapSavedSynthesisID = synID
        state.drafts.removeValue(forKey: pair.draftKey)
        var record = state.chapterWraps[wrapChapterKey] ?? ChapterWrapRecord(chapterKey: wrapChapterKey, chapterTitle: wrapChapterTitle)
        record.synthesisNoteID = synID
        record.updatedAt = AppEnvironment.current.clock.now().timeIntervalSince1970
        state.chapterWraps[wrapChapterKey] = record
        saveState()
        session.showToast("Saved with both links")
    }
}
