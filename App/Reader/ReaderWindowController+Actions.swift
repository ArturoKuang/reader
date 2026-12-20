import AppKit
import ReaderCore
import SwiftUI
import UniformTypeIdentifiers

extension ReaderWindowController {
    // MARK: - View Menu

    @objc func hideSidebar(_ sender: Any?) { session?.setSidebar(.hidden); applyChrome() }
    @objc func showThumbnails(_ sender: Any?) { session?.setSidebar(.thumbnails); applyChrome() }
    @objc func showContents(_ sender: Any?) { session?.setSidebar(.tableOfContents); applyChrome() }
    @objc func showHighlightsAndNotes(_ sender: Any?) { session?.setSidebar(.highlightsAndNotes); applyChrome() }
    @objc func showBookmarks(_ sender: Any?) { session?.setSidebar(.bookmarks); applyChrome() }
    @objc func showMarks(_ sender: Any?) { session?.setSidebar(.marks); applyChrome() }

    @objc func showContactSheet(_ sender: Any?) {
        guard let session else { return }
        if session.sidebar != .contactSheet { previousSidebar = session.sidebar }
        session.setSidebar(.contactSheet)
        applyChrome()
    }

    @objc func toggleSidebar(_ sender: Any?) {
        guard let session else { return }
        if session.sidebar == .hidden {
            session.setSidebar(previousSidebar == .hidden ? .thumbnails : previousSidebar)
        } else if session.sidebar == .contactSheet {
            session.setSidebar(previousSidebar == .contactSheet ? .thumbnails : previousSidebar)
        } else {
            previousSidebar = session.sidebar
            session.setSidebar(.hidden)
        }
        applyChrome()
    }

    @objc func toggleContinuous(_ sender: Any?) { chooseLayout(.continuous) }
    @objc func singlePage(_ sender: Any?) { chooseLayout(.single) }
    @objc func twoPages(_ sender: Any?) { chooseLayout(.twoPages) }

    private func chooseLayout(_ layout: ReadingLayout) {
        guard let session else { return }
        if session.sidebar == .contactSheet {
            let back = previousSidebar == .hidden || previousSidebar == .contactSheet ? SidebarMode.thumbnails : previousSidebar
            session.setSidebar(back)
        }
        switch layout {
        case .continuous:
            session.setTwoPages(false)
            session.setContinuous(true)
        case .single:
            session.setTwoPages(false)
            session.setContinuous(false)
        case .twoPages:
            session.setContinuous(false)
            session.setTwoPages(true)
        case .contact:
            break
        }
        activePaneController?.applyDisplayMode()
        applyChrome()
    }

    @objc func actualSize(_ sender: Any?) {
        if let lightbox = imageLightbox { lightbox.resetZoom(); return }
        activePaneController?.actualSize()
    }
    @objc func zoomToFit(_ sender: Any?) {
        if let lightbox = imageLightbox { lightbox.resetZoom(); return }
        activePaneController?.zoomToFit()
    }
    @objc func fitWidth(_ sender: Any?) { activePaneController?.fitWidth() }
    @objc func zoomIn(_ sender: Any?) {
        if let lightbox = imageLightbox { lightbox.zoomIn(); return }
        guard let session else { return }
        activePaneController?.zoomIn()
        session.showToast("\(Int((session.zoom * 100).rounded()))%")
    }
    @objc func zoomOut(_ sender: Any?) {
        if let lightbox = imageLightbox { lightbox.zoomOut(); return }
        guard let session else { return }
        activePaneController?.zoomOut()
        session.showToast("\(Int((session.zoom * 100).rounded()))%")
    }
    @objc func zoomToSelection(_ sender: Any?) { pdfController?.zoomToSelection() }
    @objc func rotateLeft(_ sender: Any?) { session?.rotate(clockwise: false); pdfController?.refreshAnnotations() }
    @objc func rotateRight(_ sender: Any?) { session?.rotate(clockwise: true); pdfController?.refreshAnnotations() }
    @objc func togglePanel(_ sender: Any?) { session?.togglePanel(); applyChrome() }
    @objc func showNotesTab(_ sender: Any?) { session?.show(tab: .notes, forceOpen: true); applyChrome() }
    @objc func showWordsTab(_ sender: Any?) { session?.show(tab: .words, forceOpen: true); applyChrome() }
    @objc func showAskTab(_ sender: Any?) { session?.openAskAI(); applyChrome() }

    @objc func chooseLineSpacing(_ sender: NSMenuItem) {
        guard let session else { return }
        session.package.state.epubLine = sender.tag
        appearanceDidChange(from: sender)
    }

    @objc func chooseMargin(_ sender: NSMenuItem) {
        guard let session else { return }
        session.package.state.epubMargin = sender.tag
        appearanceDidChange(from: sender)
    }

    @objc func chooseJustify(_ sender: NSMenuItem) {
        guard let session else { return }
        session.package.state.epubJustify.toggle()
        appearanceDidChange(from: sender)
    }

    @objc func chooseTheme(_ sender: NSMenuItem) {
        guard let session else { return }
        session.package.state.epubTheme = sender.title.lowercased()
        appearanceDidChange(from: sender)
        updateTTSTheme()
    }

    @objc func chooseFont(_ sender: NSMenuItem) {
        guard let session else { return }
        session.package.state.epubFont = sender.title
        appearanceDidChange(from: sender)
    }

    @objc func showMarginNotes(_ sender: Any?) { session?.toggleMarginNotes(); applyChrome() }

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

    @objc override func selectAll(_ sender: Any?) {
        if let text = window?.firstResponder as? NSTextView, text.isEditable || text.isFieldEditor {
            text.selectAll(sender)
            return
        }
        guard let session else {
            (window?.firstResponder as? NSText)?.selectAll(sender)
            return
        }
        if session.sidebar == .marks, let responder = window?.firstResponder as? NSView, responder.isDescendant(of: sidebarHost.view) {
            let allMarks = Set(session.marks.map(\.id) + session.globalMarks.map(\.id))
            session.markSelection = allMarks
            return
        }
        if session.panelVisible && session.panelTab == .words {
            session.wordSelection = Set(session.words.map(\.id))
            return
        }
        let showingNotes = (session.panelVisible && (session.panelTab == .notes || session.panelTab == .highlights)) || session.sidebar == .highlightsAndNotes
        if showingNotes {
            session.annotationSelection = Set(session.visibleAnnotations.map(\.id))
            return
        }
        if session.sidebar == .marks {
            session.markSelection = Set(session.marks.map(\.id) + session.globalMarks.map(\.id))
            return
        }
        (window?.firstResponder as? NSText)?.selectAll(sender)
    }

    @objc func delete(_ sender: Any?) {
        if let text = window?.firstResponder as? NSTextView, text.isEditable {
            text.delete(sender)
            return
        }
        guard let session else { return }
        if !session.markSelection.isEmpty && session.sidebar == .marks {
            session.deleteSelectedMarks()
            return
        }
        if !session.wordSelection.isEmpty && session.panelVisible && session.panelTab == .words {
            session.deleteSelectedWords()
            return
        }
        if !session.annotationSelection.isEmpty {
            session.deleteSelectedAnnotations()
        }
    }

    @objc func copyAllNotes(_ sender: Any?) {
        guard let session else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(session.annotationMarkdown(session.annotations), forType: .string)
    }

    // MARK: - Popovers & Navigation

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

    @objc func slideshow(_ sender: Any?) {
        if slideshowTimer != nil { stopSlideshow(); return }
        window?.toggleFullScreen(nil)
        slideshowTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            self?.nextPage(nil)
        }
    }

    func stopSlideshow() {
        slideshowTimer?.invalidate()
        slideshowTimer = nil
    }

    @objc func goBack(_ sender: Any?) {
        guard let session else { return }
        let current = activePaneController?.currentPosition() ?? ReadingPosition(page: session.page)
        if let position = session.backPosition(current: current) {
            reveal(position)
            return
        }
        _ = pdfController?.goBack()
    }

    @objc func goForward(_ sender: Any?) {
        guard let session else { return }
        let current = activePaneController?.currentPosition() ?? ReadingPosition(page: session.page)
        if let position = session.forwardPosition(current: current) {
            reveal(position)
            return
        }
        _ = pdfController?.goForward()
    }

    @objc func nextPage(_ sender: Any?) { activePaneController?.nextPage() }
    @objc func previousPage(_ sender: Any?) { activePaneController?.previousPage() }
    @objc func nextChapter(_ sender: Any?) { webController?.nextPage() }
    @objc func previousChapter(_ sender: Any?) { webController?.previousPage() }

    @objc func goToPage(_ sender: Any?) {
        guard let session, let window else { return }
        let alert = NSAlert()
        alert.messageText = "Go to Page"
        alert.informativeText = session.isPDF ? "Enter a page from 1 to \(session.pageCount)." : "Enter a section number."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        field.stringValue = "\(session.page)"
        alert.accessoryView = field
        alert.addButton(withTitle: "Go")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let page = Int(field.stringValue) else { return }
            self?.reveal(ReadingPosition(page: page))
        }
    }

    // MARK: - Find

    @objc func find(_ sender: Any?) {
        activePaneController?.focusFind()
    }

    func claimFindSession(from controller: NSViewController) {
        for pane in readingPanes {
            pane.controller.ownsFindSession = (pane.controller === controller)
        }
    }

    func showFindCount(_ index: Int, of total: Int) {
        let text = total > 0 ? "\(index) of \(total)" : ""
        activePaneController?.setFindCount(text)
    }

    func searchFieldDidEndSearching(_ sender: NSSearchField) {
        if let session, let previous = session.sidebarBeforeSearch {
            session.setSidebar(previous)
            session.sidebarBeforeSearch = nil
        }
        activePaneController?.setFindCount("")
    }

    @objc func findNext(_ sender: Any?) { activePaneController?.findNext() }
    @objc func findPrevious(_ sender: Any?) { activePaneController?.findPrevious() }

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

    func presentLookup() {
        dismissSelectionBar()
        if let pdf = pdfController {
            pdf.showLookup()
        } else if let web = webController {
            web.showLookup()
        }
    }

    @objc func lookUp(_ sender: Any?) {
        session?.withSelection { [weak self] in
            guard let self, let session = self.session else { return }
            session.lookUp()
            self.applyChrome()
        }
    }

    @objc func askAI(_ sender: Any?) {
        session?.withSelection { [weak self] in
            guard let self, let session = self.session else { return }
            session.openAskAI()
            self.applyChrome()
        }
    }

    @objc func explainSimply(_ sender: Any?) {
        session?.withSelection { [weak self] in
            guard let self, let session = self.session else { return }
            session.askUsingActiveTarget(purpose: .explainSimply)
            self.applyChrome()
        }
    }

    @objc func summarizeSection(_ sender: Any?) {
        session?.withSelection { [weak self] in
            guard let self, let session = self.session else { return }
            session.askUsingActiveTarget(purpose: .summarizeSection)
            self.applyChrome()
        }
    }

    @objc func showChapterBrief(_ sender: Any?) {
        guard let session, let parent = window else { return }
        session.loadOrGenerateChapterBrief(forceRegenerate: false)
        weak var sheetWindow: NSWindow?
        let view = ChapterBriefSheetView(
            session: session,
            onOpenPage: { [weak self] page in
                self?.reveal(ReadingPosition(page: page))
            },
            onClose: {
                if let sheet = sheetWindow {
                    parent.endSheet(sheet)
                }
            }
        )
        let host = NSHostingController(rootView: view)
        let sheet = NSWindow(contentViewController: host)
        sheet.styleMask = [.titled, .closable, .resizable]
        sheet.title = "Pre-Read Chapter Brief"
        sheetWindow = sheet
        parent.beginSheet(sheet)
    }

    @objc func unpackPassage(_ sender: Any?) {
        session?.withSelection { [weak self] in
            guard let self, let session = self.session, let parent = self.window else { return }
            guard let selection = session.selection,
                  !selection.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                session.showToast("Select a passage to unpack")
                return
            }
            self.dismissSelectionBar()
            session.unpackPassage(selection, forceRegenerate: false)
            weak var sheetWindow: NSWindow?
            let view = UnpackPassageSheetView(
                session: session,
                onOpenPage: { [weak self] page in
                    self?.reveal(ReadingPosition(page: page))
                },
                onClose: {
                    if let sheet = sheetWindow {
                        parent.endSheet(sheet)
                    }
                }
            )
            let host = NSHostingController(rootView: view)
            let sheet = NSWindow(contentViewController: host)
            sheet.styleMask = [.titled, .closable]
            sheet.title = "Unpack Passage"
            sheetWindow = sheet
            parent.beginSheet(sheet)
        }
    }

    @objc func showRecallCheckpoint(_ sender: Any?) {
        guard let session, let parent = window else { return }
        session.recallAIState = .idle
        weak var sheetWindow: NSWindow?
        let view = RecallCheckpointSheetView(
            session: session,
            onClose: {
                if let sheet = sheetWindow {
                    parent.endSheet(sheet)
                }
            }
        )
        let host = NSHostingController(rootView: view)
        let sheet = NSWindow(contentViewController: host)
        sheet.styleMask = [.titled, .closable]
        sheet.title = "Recall Checkpoint"
        sheetWindow = sheet
        parent.beginSheet(sheet)
    }

    @objc func bookmarkPage(_ sender: Any?) { session?.addBookmark(); applyChrome() }

    @objc func copyCitation(_ sender: Any?) {
        session?.withSelection { [weak self] in
            guard let text = self?.session?.copyCitation() else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    // MARK: - Menu Validation & Vault Linking

    @objc func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let session else { return false }
        switch menuItem.action {
        case #selector(hideSidebar(_:)): menuItem.state = session.sidebar == .hidden ? .on : .off
        case #selector(showThumbnails(_:)): menuItem.state = session.sidebar == .thumbnails ? .on : .off
        case #selector(showContents(_:)): menuItem.state = session.sidebar == .tableOfContents ? .on : .off
        case #selector(showHighlightsAndNotes(_:)): menuItem.state = session.sidebar == .highlightsAndNotes ? .on : .off
        case #selector(showBookmarks(_:)): menuItem.state = session.sidebar == .bookmarks ? .on : .off
        case #selector(showMarks(_:)): menuItem.state = session.sidebar == .marks ? .on : .off
        case #selector(toggleContinuous(_:)): menuItem.state = readingLayout == .continuous ? .on : .off
        case #selector(singlePage(_:)): menuItem.state = readingLayout == .single ? .on : .off
        case #selector(twoPages(_:)): menuItem.state = readingLayout == .twoPages ? .on : .off
        case #selector(showContactSheet(_:)): menuItem.state = readingLayout == .contact ? .on : .off
        case #selector(togglePanel(_:)): menuItem.state = session.panelVisible ? .on : .off
        case #selector(showMarginNotes(_:)): menuItem.state = session.showMarginNotes ? .on : .off
        case #selector(toggleReadAloud(_:)): menuItem.state = (isTTSPresented && tts.state.mode == .audio) ? .on : .off
        case #selector(toggleSilentPacer(_:)): menuItem.state = (isTTSPresented && tts.state.mode == .pacer) ? .on : .off
        case #selector(toggleFocusSpotlight(_:)): menuItem.state = (isTTSPresented && tts.state.spotlightEnabled) ? .on : .off
        case #selector(togglePreferAudiobook(_:)):
            menuItem.state = AppEnvironment.current.settings.load().ttsPreferAudiobook ? .on : .off
        case #selector(delete(_:)):
            if let text = window?.firstResponder as? NSTextView, text.isEditable { return true }
            return !session.annotationSelection.isEmpty || !session.wordSelection.isEmpty || !session.markSelection.isEmpty
        case #selector(revealInObsidian(_:)), #selector(revealVocabulary(_:)), #selector(openVaultFolder(_:)), #selector(pauseVault(_:)), #selector(showVaultSettings(_:)):
            if menuItem.action == #selector(pauseVault(_:)) {
                menuItem.title = session.vaultEnabled ? "Pause Saving to Vault" : "Resume Saving to Vault"
            }
            return session.usesVault
        case #selector(linkVaultFolder(_:)):
            menuItem.title = session.usesVault ? "Unlink Vault Book Folder" : "Link to Vault Book Folder…"
            return true
        case #selector(nextChapter(_:)), #selector(previousChapter(_:)):
            return webController != nil
        case #selector(bookmarkPage(_:)):
            menuItem.title = session.bookmarkExistsForCurrentPosition() ? "Remove Bookmark" : "Add Bookmark"
            return true
        case #selector(chooseTheme(_:)), #selector(chooseFont(_:)), #selector(chooseLineSpacing(_:)), #selector(chooseMargin(_:)), #selector(chooseJustify(_:)):
            if let state = appearanceState(for: menuItem) { menuItem.state = state }
            return webController != nil
        default: break
        }
        return true
    }

    func showTipStrip() {
        guard AppEnvironment.current.showsFirstRunTips else { return }
        guard !UserDefaults.standard.bool(forKey: "reader.didShowTips"), let content = window?.contentView else { return }
        UserDefaults.standard.set(true, forKey: "reader.didShowTips")
        let label = NSTextField(labelWithString: "Select text to highlight · \(AppShortcuts.display(.addNote)) adds a note · \(AppShortcuts.display(.showHighlightsAndNotes)) shows them all")
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        label.backgroundColor = .windowBackgroundColor
        label.drawsBackground = true
        label.alignment = .center
        label.frame = NSRect(x: 0, y: content.bounds.height - 28, width: content.bounds.width, height: 24)
        label.autoresizingMask = [.width, .minYMargin]
        content.addSubview(label)
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { label.removeFromSuperview() }
    }
}
