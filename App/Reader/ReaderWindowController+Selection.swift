import AppKit
import ReaderCore
import UniformTypeIdentifiers

extension ReaderWindowController {
    @objc func exportNotes(_ sender: Any?) {
        guard let session else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = session.bookURL.deletingPathExtension().lastPathComponent + " notes.md"
        panel.begin { [weak self] response in
            guard response == .OK, let session = self?.session, let url = panel.url else { return }
            try? session.annotationMarkdown(session.annotations).write(to: url, atomically: true, encoding: .utf8)
        }
    }

    @objc func copyAllNotes(_ sender: Any?) {
        guard let session else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(session.annotationMarkdown(session.annotations), forType: .string)
    }

    // MARK: - Help and Notes

    var currentReadingPosition: ReadingPosition {
        activePaneController?.currentPosition() ?? ReadingPosition(page: session?.page, zoom: session?.zoom)
    }

    /// Called when a selection is finished. The card offers help and does nothing until asked.
    func offerHelp(in pane: any ReadingPaneContent) {
        guard pane.session.settings.showSelectionBar, pane.view.window != nil,
              let selection = pane.session.selection, selection.text.contains(where: { !$0.isWhitespace }) else { return }
        helpCard.offer(selection, in: pane, window: self)
    }

    /// Look Up shows the word's dictionary entry at once, with the tutor one press away.
    func lookUpSelection() {
        guard let pane = activePaneController, let selection = pane.session.selection else { return NSSound.beep() }
        let model = PassageHelpModel(selection: selection, session: pane.session)
        model.consultDictionary()
        helpCard.open(model, in: pane, window: self)
    }

    func closeHelp() { helpCard.close() }

    func presentNote(_ requestedID: String) {
        guard let id = session?.annotation(matching: requestedID)?.id else { return }
        notePopover.closeIfShown()
        closeHelp()
        if let pdf = pdfController {
            let host = pdf.noteHostView
            guard showNote(id, relativeTo: pdf.noteRect(for: id, reveal: true), of: host, bottomInset: pdf.ttsBottomInset) else { return }
            pdf.noteEditor = notePopover
            notePopover.stopTracking = { [weak pdf] in pdf?.noteEditor = nil }
        } else if let web = webController {
            let host = web.noteHostView
            let request = notePopover.presentation
            web.noteRect(for: id) { [weak self, weak web, weak host] rect, marginX in
                guard let self, let web, let host, self.webController === web, web.noteHostView === host,
                      self.notePopover.presentation == request,
                      self.showNote(id, relativeTo: rect, of: host, bottomInset: web.ttsBottomInset, marginX: marginX) else { return }
                web.noteEditor = self.notePopover
                if rect != nil {
                    web.trackNote(id)
                    if web.session.isArticle {
                        var previous: CGFloat?
                        self.notePopover.onLayout = { [weak web] height in
                            guard height != previous else { return }
                            previous = height
                            web?.reserveNoteSpace(height, for: id)
                        }
                        self.notePopover.onLayout?(self.notePopover.spaceBelow)
                    }
                }
                self.notePopover.stopTracking = { [weak web] in
                    web?.trackNote(nil)
                    web?.noteEditor = nil
                }
            }
        } else if let host = window?.contentView {
            _ = showNote(id, relativeTo: nil, of: host, bottomInset: 0)
        }
    }

    private func showNote(_ id: String, relativeTo rect: NSRect?, of host: NSView, bottomInset: CGFloat, marginX: Double? = nil) -> Bool {
        guard let session, host.window != nil, !host.isHiddenOrHasHiddenAncestor else { return false }
        let anchor = rect ?? NSRect(x: host.bounds.midX, y: host.bounds.midY, width: 1, height: 1)
        guard let token = session.beginNoteEdit(id: id) else { return false }
        notePopover.show(id: id, token: token, session: session, relativeTo: anchor, of: host, bottomInset: bottomInset, marginX: marginX)
        return true
    }

    // MARK: - Tools & Annotations

    @objc func highlight1(_ sender: Any?) { highlight(1) }
    @objc func highlight2(_ sender: Any?) { highlight(2) }
    @objc func highlight3(_ sender: Any?) { highlight(3) }
    @objc func highlight4(_ sender: Any?) { highlight(4) }
    @objc func highlight5(_ sender: Any?) { highlight(5) }
    @objc func highlight6(_ sender: Any?) { highlight(6) }
    @objc func highlightLast(_ sender: Any?) { session?.highlightLast(); pdfController?.refreshAnnotations(); applyChrome() }

    func highlight(_ color: Int) {
        session?.withSelection { [weak self] in
            guard let self, let session = self.session else { return }
            session.highlight(color: color)
            self.pdfController?.refreshAnnotations()
            self.applyChrome()
        }
    }

    @objc func addNote(_ sender: Any?) {
        session?.withSelection { [weak self] in
            guard let self, let session = self.session else { return }
            if session.selection?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                session.addNote()
            } else if let hit = session.lastAnnotationHit {
                session.openAnnotation(hit)
            } else {
                NSSound.beep()
            }
            self.pdfController?.refreshAnnotations()
            self.applyChrome()
        }
    }

    @objc func copyCitation(_ sender: Any?) {
        session?.withSelection { [weak self] in
            guard let text = self?.session?.copyCitation() else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }
}
