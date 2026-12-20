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

    // MARK: - Selection Popovers

    func showSelectionBar(relativeTo rect: NSRect, in host: NSView) {
        guard let session, host.window != nil else { return }
        selectionBar.show(session: session, relativeTo: rect, of: host)
    }

    func dismissSelectionBar() { selectionBar.dismiss() }

    func presentNote(_ id: String) {
        notePopover.closeIfShown()
        if let pdf = pdfController {
            let host = pdf.noteHostView
            showNote(id, relativeTo: pdf.noteRect(for: id), of: host)
        } else if let web = webController {
            let host = web.noteHostView
            web.noteRect(for: id) { [weak self] rect in
                self?.showNote(id, relativeTo: rect, of: host)
            }
        } else if let host = window?.contentView {
            showNote(id, relativeTo: nil, of: host)
        }
    }

    private func showNote(_ id: String, relativeTo rect: NSRect?, of host: NSView) {
        guard let session, host.window != nil else { return }
        let anchor = rect ?? NSRect(x: host.bounds.midX, y: host.bounds.midY, width: 1, height: 1)
        notePopover.closeIfShown()
        guard let token = session.beginNoteEdit(id: id) else { return }
        notePopover.show(id: id, token: token, session: session, relativeTo: anchor, of: host)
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
