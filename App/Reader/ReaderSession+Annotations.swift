import AppKit
import ReaderCore
import UniformTypeIdentifiers

extension ReaderSession {
    func highlight(color: Int) {
        guard HighlightPalette.isValid(color), let selection, !selection.text.isEmpty else { return }
        let anchor = AnnotationAnchor(text: selection.text, page: selection.page, cfi: selection.cfi, section: selection.section, prefix: selection.prefix, suffix: selection.suffix, rects: selection.rects)
        if let existing = existingHighlight(for: selection) {
            recolorAnnotation(id: existing.id, color: color)
            showToast("Highlighted with \(HighlightCallout.name(for: color))")
            return
        }
        editAnnotations("Highlight") {
            _ = AnnotationEdit.addHighlight(selection: anchor, color: color, id: IDs.make("h"), package: &package)
        }
        showToast("Highlighted with \(HighlightCallout.name(for: color))")
    }

    func deleteHighlight(id: String) {
        removeAnnotationCompletely(id: id)
    }

    func highlightLast() {
        highlight(color: package.state.lastHighlightColor)
    }

    func existingHighlight(for selection: SelectionContext) -> HighlightEntry? {
        AnnotationIndex.highlight(matchingQuote: selection.text, page: selection.page, cfi: selection.cfi, rects: selection.rects, prefix: selection.prefix, suffix: selection.suffix, in: highlights)
    }

    func addNote(body: String = "", ai: Bool = false, provider: String? = nil) {
        guard let selection, !selection.text.isEmpty else { return }
        let anchor = AnnotationAnchor(text: selection.text, page: selection.page, cfi: selection.cfi, section: selection.section ?? sectionTitle, prefix: selection.prefix, suffix: selection.suffix, rects: selection.rects)
        var opened: String?
        let now = ISO8601Clock.string()
        editAnnotations("Add Note") {
            let highlightID = IDs.make("h")
            let created = AnnotationEdit.addNote(toSelection: anchor, color: package.state.lastHighlightColor, highlightID: highlightID, noteID: highlightID, now: now, package: &package)
            if let noteID = created.note?.id, !body.isEmpty {
                AnnotationEdit.updateNoteBody(id: noteID, body: body, now: now, package: &package)
                if let index = package.notes.notes.firstIndex(where: { $0.id == noteID }) {
                    package.notes.notes[index].ai = ai
                    package.notes.notes[index].provider = provider
                }
            }
            opened = created.highlight?.id ?? created.note?.id
        }
        show(tab: .notes)
        if let opened {
            lastAnnotationHit = opened
            onPresentNote?(opened)
        }
    }

    func addNote(to selection: SelectionContext, body: String, ai: Bool, provider: String?) {
        let anchor = AnnotationAnchor(text: selection.text, page: selection.page, cfi: selection.cfi, section: selection.section ?? sectionTitle, prefix: selection.prefix, suffix: selection.suffix, rects: selection.rects)
        let now = ISO8601Clock.string()
        editAnnotations("Add Note") {
            let highlightID = IDs.make("h")
            let created = AnnotationEdit.addNote(toSelection: anchor, color: package.state.lastHighlightColor, highlightID: highlightID, noteID: highlightID, now: now, package: &package)
            if let noteID = created.note?.id {
                AnnotationEdit.updateNoteBody(id: noteID, body: body, now: now, package: &package)
                if let index = package.notes.notes.firstIndex(where: { $0.id == noteID }) {
                    package.notes.notes[index].ai = ai
                    package.notes.notes[index].provider = provider
                }
            }
        }
    }

    func toggleNote(_ id: String) {
        if expandedNotes.contains(id) { expandedNotes.remove(id) } else { expandedNotes.insert(id) }
    }

    func expandAllNotes() { expandedNotes = Set(package.notes.notes.map(\.id)) }
    func collapseAllNotes() { expandedNotes.removeAll() }

    var annotations: [Annotation] {
        AnnotationIndex.items(highlights: highlights, notes: notes)
    }

    var visibleAnnotations: [Annotation] {
        let filtered = AnnotationIndex.filter(AnnotationIndex.filter(annotations, kind: annotationFilter), query: annotationQuery)
        return AnnotationIndex.sort(filtered, annotationSortRecent ? .recentlyEdited : .position)
    }

    func editAnnotations(_ name: String, _ change: () -> Void) {
        flushNoteBodies()
        let previousHighlights = package.highlights.highlights
        let previousNotes = package.notes.notes
        let previousColor = package.state.lastHighlightColor
        change()
        guard package.highlights.highlights != previousHighlights
            || package.notes.notes != previousNotes
            || package.state.lastHighlightColor != previousColor else { return }
        undoManager?.registerUndo(withTarget: self) { session in
            session.editAnnotations(name) {
                session.package.highlights.highlights = previousHighlights
                session.package.notes.notes = previousNotes
                session.package.state.lastHighlightColor = previousColor
            }
        }
        undoManager?.setActionName(name)
        revokeStaleNoteEdits()
        annotationsDidChange()
    }

    private func annotationsDidChange() {
        annotationRevision += 1
        publishAnnotationsChanged()
        dirty()
    }

    func annotation(matching id: String) -> Annotation? {
        AnnotationIndex.resolve(id: id, in: package)
    }

    func openAnnotation(_ id: String) {
        onPresentNote?(id)
    }

    // MARK: - Note Editing

    /// Claims the note for one editor. `id` may be a highlight id or a note id.
    func beginNoteEdit(id: String) -> NoteEditToken? {
        let begun = noteEdits.begin(id: id, newNoteID: highlights.contains(where: { $0.id == id }) ? id : IDs.make("n"), package: &package, now: ISO8601Clock.string())
        guard let begun else { return nil }
        for previous in begun.superseded { noteEditFinished(previous.result) }
        dismissNoteEditors(begun.superseded.map(\.token))
        return begun.token
    }

    func isNoteEditActive(_ token: NoteEditToken) -> Bool {
        noteEdits.isActive(token)
    }

    /// Typing from an editor. Ignored once the editor has ended or lost its note.
    func queueNoteBody(_ token: NoteEditToken, body: String) {
        guard noteEdits.queue(token, body: body) else { return }
        noteSaveTimer?.invalidate()
        let timer = Timer(timeInterval: 0.3, repeats: false) { [weak self] _ in
            self?.flushNoteBodies()
        }
        RunLoop.main.add(timer, forMode: .common)
        noteSaveTimer = timer
    }

    func flushNoteBodies() {
        noteSaveTimer?.invalidate()
        noteSaveTimer = nil
        guard noteEdits.hasPending else { return }
        if noteEdits.flush(package: &package, now: ISO8601Clock.string()) {
            annotationsDidChange()
        }
    }

    func endNoteEdit(_ token: NoteEditToken) {
        guard let result = noteEdits.end(token, package: &package, now: ISO8601Clock.string()) else { return }
        noteEditFinished(result)
    }

    func endAllNoteEdits() {
        let tokens = noteEdits.tokens
        for token in tokens { endNoteEdit(token) }
        dismissNoteEditors(tokens)
    }

    private func noteEditFinished(_ result: NoteEditResult) {
        if let undo = result.undo { registerNoteRestore(undo) }
        if result.changed || result.undo != nil { annotationsDidChange() }
        onNoteEditEnded?()
    }

    private func registerNoteRestore(_ state: NoteState) {
        undoManager?.registerUndo(withTarget: self) { session in
            session.restoreNote(state)
        }
        undoManager?.setActionName("Edit Note")
    }

    private func restoreNote(_ state: NoteState) {
        flushNoteBodies()
        guard let replaced = state.restore(into: &package) else { return }
        registerNoteRestore(replaced)
        revokeStaleNoteEdits()
        annotationsDidChange()
    }

    func revokeStaleNoteEdits() {
        dismissNoteEditors(noteEdits.revokeStale(package: package))
    }

    private func dismissNoteEditors(_ tokens: [NoteEditToken]) {
        guard !tokens.isEmpty else { return }
        noteEditGeneration += 1
        onDismissNoteEditors?(tokens)
    }

    // MARK: - Recolor and Removal

    func recolorAnnotation(id: String, color: Int) {
        editColors("Recolor Highlight", ids: [id], color: color)
    }

    func recolorAnnotations(ids: Set<String>, color: Int) {
        editColors("Recolor", ids: ids, color: color)
    }

    /// Undo puts back only the colors, so it cannot rewind note text typed around the recolor.
    private func editColors(_ name: String, ids: Set<String>, color: Int) {
        guard HighlightPalette.isValid(color) else { return }
        let targets = Set(ids.compactMap { annotation(matching: $0)?.highlight?.id })
        guard !targets.isEmpty else { return }
        let previous = Dictionary(highlights.filter { targets.contains($0.id) }.map { ($0.id, $0.color) }, uniquingKeysWith: { first, _ in first })
        let previousLast = package.state.lastHighlightColor
        AnnotationEdit.recolor(ids: targets, color: color, package: &package)
        registerColorRestore(name, colors: previous, last: previousLast)
        annotationsDidChange()
    }

    private func registerColorRestore(_ name: String, colors: [String: Int], last: Int) {
        undoManager?.registerUndo(withTarget: self) { session in
            var replaced: [String: Int] = [:]
            for index in session.package.highlights.highlights.indices {
                let id = session.package.highlights.highlights[index].id
                guard let color = colors[id] else { continue }
                replaced[id] = session.package.highlights.highlights[index].color
                session.package.highlights.highlights[index].color = color
            }
            let replacedLast = session.package.state.lastHighlightColor
            session.package.state.lastHighlightColor = last
            session.registerColorRestore(name, colors: replaced, last: replacedLast)
            session.annotationsDidChange()
        }
        undoManager?.setActionName(name)
    }

    private func prepareRemoval(ids: Set<String>) {
        let prepared = noteEdits.prepareRemoval(ids: ids, package: &package, now: ISO8601Clock.string())
        dismissNoteEditors(prepared.revoked)
        if prepared.changed { annotationsDidChange() }
    }

    func removeNoteOnly(id: String) {
        prepareRemoval(ids: [id])
        editAnnotations("Remove Note") {
            AnnotationEdit.removeNoteOnly(id: id, package: &package)
        }
    }

    func removeAnnotationCompletely(id: String) {
        recordDeletion(ids: [id])
        prepareRemoval(ids: [id])
        editAnnotations("Remove Highlight") {
            AnnotationEdit.removeAnnotation(id: id, package: &package)
        }
    }

    /// The vault and sync need the ids removed on purpose, with each highlight's linked note.
    private func recordDeletion(ids: Set<String>) {
        var removed = ids
        for item in annotations where ids.contains(item.id) {
            if let id = item.highlight?.id { removed.insert(id) }
            if let id = item.note?.id { removed.insert(id) }
        }
        for highlight in highlights where ids.contains(highlight.id) {
            if let id = highlight.noteID { removed.insert(id) }
        }
        deletedAnnotationIDs.formUnion(removed)
        if let hit = lastAnnotationHit, removed.contains(hit) { lastAnnotationHit = nil }
        annotationSelection.subtract(removed)
    }

    func deleteSelectedAnnotations() {
        deleteAnnotations(ids: annotationSelection)
    }

    func deleteAnnotations(ids: Set<String>) {
        if deletingAnnotations { return }
        flushNoteBodies()
        let chosen = annotations.filter { ids.contains($0.id) }
        guard !chosen.isEmpty else { return }
        deletingAnnotations = true
        defer { deletingAnnotations = false }
        let typed = chosen.filter { !$0.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if typed.count > 1 {
            let alert = NSAlert()
            alert.messageText = "Delete \(typed.count) notes?"
            alert.addButton(withTitle: "Delete")
            alert.addButton(withTitle: "Cancel")
            alert.buttons.first?.hasDestructiveAction = true
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        recordDeletion(ids: ids)
        prepareRemoval(ids: ids)
        editAnnotations(chosen.count == 1 ? "Delete" : "Delete Annotations") {
            AnnotationEdit.remove(ids: ids, package: &package)
        }
        annotationSelection.subtract(ids)
    }

    func exportAnnotations(_ items: [Annotation]) {
        guard !items.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "Notes.md"
        panel.begin { [weak self] response in
            guard response == .OK, let self, let url = panel.url else { return }
            try? self.annotationMarkdown(items).write(to: url, atomically: true, encoding: .utf8)
        }
    }

    func toggleMarginNotes() {
        showMarginNotes.toggle()
        package.state.showMarginNotes = showMarginNotes
        publishAnnotationsChanged()
        saveViewQuietly()
    }

    func annotationMarkdown(_ items: [Annotation]) -> String {
        AnnotationExport.markdown(book: bookURL.deletingPathExtension().lastPathComponent, items: items, path: bookURL.path)
    }
}
