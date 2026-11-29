import AppKit
import ReaderCore
import SwiftUI
import UniformTypeIdentifiers

extension ReaderWindowController {
    // MARK: - View Menu

    @objc func hideSidebar(_ sender: Any?) { session.setSidebar(.hidden); applyChrome() }
    @objc func showThumbnails(_ sender: Any?) { session.setSidebar(.thumbnails); applyChrome() }
    @objc func showContents(_ sender: Any?) { session.setSidebar(.tableOfContents); applyChrome() }
    @objc func showHighlightsAndNotes(_ sender: Any?) { session.setSidebar(.highlightsAndNotes); applyChrome() }
    @objc func showBookmarks(_ sender: Any?) { session.setSidebar(.bookmarks); applyChrome() }
    @objc func showMarks(_ sender: Any?) { session.setSidebar(.marks); applyChrome() }

    @objc func showContactSheet(_ sender: Any?) {
        if session.sidebar != .contactSheet { previousSidebar = session.sidebar }
        session.setSidebar(.contactSheet)
        applyChrome()
    }

    @objc func toggleSidebar(_ sender: Any?) {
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
        pdfController?.applyDisplayMode()
        webController?.applyDisplayMode()
        applyChrome()
    }

    @objc func actualSize(_ sender: Any?) { pdfController?.actualSize(); webController?.actualSize() }
    @objc func zoomToFit(_ sender: Any?) { pdfController?.zoomToFit(); webController?.zoomToFit() }
    @objc func fitWidth(_ sender: Any?) { pdfController?.fitWidth(); webController?.fitWidth() }
    @objc func zoomIn(_ sender: Any?) { pdfController?.zoomIn(); webController?.zoom(by: 1.15); session.showToast("\(Int((session.zoom * 100).rounded()))%") }
    @objc func zoomOut(_ sender: Any?) { pdfController?.zoomOut(); webController?.zoom(by: 1 / 1.15); session.showToast("\(Int((session.zoom * 100).rounded()))%") }
    @objc func zoomToSelection(_ sender: Any?) { pdfController?.zoomToSelection() }
    @objc func rotateLeft(_ sender: Any?) { session.rotate(clockwise: false); pdfController?.refreshAnnotations() }
    @objc func rotateRight(_ sender: Any?) { session.rotate(clockwise: true); pdfController?.refreshAnnotations() }
    @objc func togglePanel(_ sender: Any?) { session.togglePanel(); applyChrome() }
    @objc func showNotesTab(_ sender: Any?) { session.show(tab: .notes); applyChrome() }
    @objc func showWordsTab(_ sender: Any?) { session.show(tab: .words); applyChrome() }
    @objc func showHighlightsTab(_ sender: Any?) { session.show(tab: .highlights); applyChrome() }
    @objc func showAskTab(_ sender: Any?) { session.show(tab: .askAI); applyChrome() }

    @objc func chooseLineSpacing(_ sender: NSMenuItem) {
        session.package.state.epubLine = sender.tag
        appearanceDidChange(from: sender)
    }

    @objc func chooseMargin(_ sender: NSMenuItem) {
        session.package.state.epubMargin = sender.tag
        appearanceDidChange(from: sender)
    }

    @objc func chooseJustify(_ sender: NSMenuItem) {
        session.package.state.epubJustify.toggle()
        appearanceDidChange(from: sender)
    }

    @objc func showAppearance(_ sender: Any?) {
        let menu = NSMenu()
        for theme in ["original", "paper", "quiet", "night"] {
            let item = NSMenuItem(title: theme.capitalized, action: #selector(chooseTheme(_:)), keyEquivalent: "")
            item.target = self
            item.state = session.package.state.epubTheme == theme ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for font in ["Original", "New York", "San Francisco", "Georgia", "Charter", "Iowan"] {
            let item = NSMenuItem(title: font, action: #selector(chooseFont(_:)), keyEquivalent: "")
            item.target = self
            item.state = session.package.state.epubFont == font ? .on : .off
            menu.addItem(item)
        }
        if let event = NSApp.currentEvent, let view = window?.contentView {
            NSMenu.popUpContextMenu(menu, with: event, for: view)
        }
    }

    @objc func chooseTheme(_ sender: NSMenuItem) {
        session.package.state.epubTheme = sender.title.lowercased()
        appearanceDidChange(from: sender)
        updateTTSTheme()
    }

    @objc func chooseFont(_ sender: NSMenuItem) {
        session.package.state.epubFont = sender.title
        appearanceDidChange(from: sender)
    }

    @objc func showMarginNotes(_ sender: Any?) { session.toggleMarginNotes(); applyChrome() }

    @objc func exportNotes(_ sender: Any?) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = session.bookURL.deletingPathExtension().lastPathComponent + " notes.md"
        panel.begin { [weak self] response in
            guard response == .OK, let self, let url = panel.url else { return }
            try? self.session.annotationMarkdown(self.session.annotations).write(to: url, atomically: true, encoding: .utf8)
        }
    }

    @objc override func selectAll(_ sender: Any?) {
        if let text = window?.firstResponder as? NSTextView, text.isEditable || text.isFieldEditor {
            text.selectAll(sender)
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
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(session.annotationMarkdown(session.annotations), forType: .string)
    }

    // MARK: - Popovers & Navigation

    func showSelectionBar(relativeTo rect: NSRect, in host: NSView) {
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
        if let pdf = pdfController, pdf.goBack() { return }
        guard let position = session.backPosition(current: pdfController?.currentPosition() ?? webController?.currentPosition() ?? ReadingPosition(page: session.page)) else { return }
        reveal(position)
    }

    @objc func goForward(_ sender: Any?) {
        if let pdf = pdfController, pdf.goForward() { return }
        guard let position = session.forwardPosition(current: pdfController?.currentPosition() ?? webController?.currentPosition() ?? ReadingPosition(page: session.page)) else { return }
        reveal(position)
    }

    @objc func nextPage(_ sender: Any?) { pdfController?.nextPage(); webController?.nextPage() }
    @objc func previousPage(_ sender: Any?) { pdfController?.previousPage(); webController?.previousPage() }
    @objc func nextChapter(_ sender: Any?) { webController?.nextPage() }
    @objc func previousChapter(_ sender: Any?) { webController?.previousPage() }

    @objc func goToPage(_ sender: Any?) {
        guard let window else { return }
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
        pdfController?.focusFind()
        webController?.focusFind()
    }

    @objc func submitSearch(_ sender: Any?) {
        let query = searchItem?.searchField.stringValue ?? ""
        session.findQuery = query
        for pane in readingPanes {
            pane.pdf?.ownsFindSession = false
            pane.web?.ownsFindSession = false
        }
        let advance = FindCommit.isExplicitAdvance()
        pdfController?.search(query, explicitAdvance: advance)
        webController?.search(query, explicitAdvance: advance)
    }

    func claimFindSession(from controller: NSViewController) {
        for pane in readingPanes {
            pane.pdf?.ownsFindSession = (pane.pdf === controller)
            pane.web?.ownsFindSession = (pane.web === controller)
        }
    }

    func showFindCount(_ index: Int, of total: Int) {
        let text = total > 0 ? "\(index) of \(total)" : ""
        pdfController?.setFindCount(text)
        webController?.setFindCount(text)
    }

    func searchFieldDidEndSearching(_ sender: NSSearchField) {
        if let previous = session.sidebarBeforeSearch {
            session.setSidebar(previous)
            session.sidebarBeforeSearch = nil
        }
        pdfController?.setFindCount("")
        webController?.setFindCount("")
    }

    @objc func findNext(_ sender: Any?) { pdfController?.findNext(); webController?.find(forward: true) }
    @objc func findPrevious(_ sender: Any?) { pdfController?.findPrevious(); webController?.find(forward: false) }

    // MARK: - Tools & Annotations

    @objc func highlight1(_ sender: Any?) { highlight(1) }
    @objc func highlight2(_ sender: Any?) { highlight(2) }
    @objc func highlight3(_ sender: Any?) { highlight(3) }
    @objc func highlight4(_ sender: Any?) { highlight(4) }
    @objc func highlight5(_ sender: Any?) { highlight(5) }
    @objc func highlight6(_ sender: Any?) { highlight(6) }
    @objc func highlightLast(_ sender: Any?) { session.highlightLast(); pdfController?.refreshAnnotations(); applyChrome() }

    func highlight(_ color: Int) {
        session.withSelection { [weak self] in
            guard let self else { return }
            self.session.highlight(color: color)
            self.pdfController?.refreshAnnotations()
            self.applyChrome()
        }
    }

    @objc func addNote(_ sender: Any?) {
        session.withSelection { [weak self] in
            guard let self else { return }
            if self.session.selection?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
                self.session.addNote()
            } else if let hit = self.session.lastAnnotationHit {
                self.session.openAnnotation(hit)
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
        session.withSelection { [weak self] in
            guard let self else { return }
            self.session.lookUp()
            self.applyChrome()
        }
    }

    @objc func askAI(_ sender: Any?) {
        session.withSelection { [weak self] in
            guard let self else { return }
            self.session.show(tab: .askAI)
            self.applyChrome()
        }
    }

    @objc func explainSimply(_ sender: Any?) {
        session.withSelection { [weak self] in
            guard let self else { return }
            self.session.ask(purpose: .explainSimply)
            self.applyChrome()
        }
    }

    @objc func summarizeSection(_ sender: Any?) {
        session.withSelection { [weak self] in
            guard let self else { return }
            self.session.ask(purpose: .summarizeSection)
            self.applyChrome()
        }
    }

    @objc func bookmarkPage(_ sender: Any?) { session.addBookmark(); applyChrome() }
    @objc func revealInObsidian(_ sender: Any?) { revealObsidian(id: nil) }

    func revealObsidian(id: String?) {
        guard session.usesVault, let vault = session.vaultName, let root = session.vaultRoot, let folder = session.bookFolder else { return }
        if session.vaultEnabled {
            session.onVaultSave?()
        }
        let fs = LocalFileSystem()
        let notesDir = Paths.join(folder, session.vaultNotesFolder.isEmpty ? "notes" : session.vaultNotesFolder)
        let item = id.flatMap { value in session.annotations.first { $0.id == value || $0.highlight?.id == value || $0.note?.id == value } }
        let blockID = item?.id ?? id

        var targetRelativeFile: String?
        if let blockID, !blockID.isEmpty, let names = try? fs.list(notesDir) {
            for name in names.sorted() where name.hasSuffix(".md") {
                let candidatePath = Paths.join(notesDir, name)
                if let text = try? fs.readString(candidatePath),
                   (text.contains("id=\(blockID)") || text.contains("^\(blockID)")) {
                    targetRelativeFile = ObsidianLink.displayPath(vaultRoot: root, absolute: candidatePath)
                    break
                }
            }
        }

        if targetRelativeFile == nil {
            let sectionText = item?.section ?? session.selection?.section ?? session.sectionTitle
            let chapter = ChapterFiles.number(in: sectionText)
            let bookTitle = session.bookURL.deletingPathExtension().lastPathComponent
            let computed = ObsidianLink.noteFile(
                vaultRoot: root,
                bookFolder: folder,
                notesFolder: session.vaultNotesFolder,
                chapter: chapter,
                bookTitle: bookTitle
            )
            let absolute = Paths.join(root, computed)
            if fs.exists(absolute) {
                targetRelativeFile = computed
            } else if session.vaultEnabled {
                try? fs.createDirectory(Paths.parent(absolute))
                let heading: String
                if let chapter {
                    let cleanSection = sectionText.trimmingCharacters(in: .whitespacesAndNewlines)
                    heading = cleanSection.isEmpty ? "# Chapter \(chapter)\n\n" : "# Chapter \(chapter) — \(cleanSection)\n\n"
                } else {
                    heading = "# \(bookTitle)\n\n"
                }
                try? fs.writeString(absolute, heading)
                targetRelativeFile = computed
            } else {
                let fallbackBookFile = ObsidianLink.noteFile(
                    vaultRoot: root,
                    bookFolder: folder,
                    notesFolder: session.vaultNotesFolder,
                    chapter: nil,
                    bookTitle: bookTitle
                )
                if fs.exists(Paths.join(root, fallbackBookFile)) {
                    targetRelativeFile = fallbackBookFile
                } else if let existing = (try? fs.list(notesDir))?.sorted().first(where: { $0.hasSuffix(".md") }) {
                    targetRelativeFile = ObsidianLink.displayPath(vaultRoot: root, absolute: Paths.join(notesDir, existing))
                } else if fs.exists(Paths.join(folder, "README.md")) {
                    targetRelativeFile = ObsidianLink.displayPath(vaultRoot: root, absolute: Paths.join(folder, "README.md"))
                } else {
                    targetRelativeFile = computed
                }
            }
        }

        if let file = targetRelativeFile,
           let url = URL(string: ObsidianLink.open(vault: vault, file: file, blockID: blockID)) {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func revealVocabulary(_ sender: Any?) {
        revealVocabularyInObsidian()
    }

    @objc func showVaultSettings(_ sender: Any?) {
        guard session.usesVault, let window, vaultSettingsSheet == nil else { return }
        let host = NSHostingController(rootView: VaultBookSettingsForm(session: session) { [weak self] in
            guard let self, let sheet = self.vaultSettingsSheet else { return }
            self.window?.endSheet(sheet)
        })
        host.sizingOptions = .preferredContentSize
        let sheet = NSWindow(contentViewController: host)
        vaultSettingsSheet = sheet
        window.beginSheet(sheet) { [weak self] _ in
            self?.vaultSettingsSheet = nil
        }
    }

    func revealVocabularyInObsidian() {
        guard session.usesVault, let vault = session.vaultName, let root = session.vaultRoot, let folder = session.bookFolder else { return }
        if session.vaultEnabled {
            session.onVaultSave?()
        }
        let fs = LocalFileSystem()
        let settings = VaultBookSettings(
            notesFolder: session.vaultNotesFolder,
            vocabularyFile: session.vaultVocabularyFile.isEmpty ? nil : session.vaultVocabularyFile
        )
        let absolute = VaultPaths.vocabularyFile(bookFolder: folder, settings: settings, fs: fs)
        if !fs.exists(absolute), session.vaultEnabled {
            try? fs.createDirectory(Paths.parent(absolute))
            let title = session.bookURL.deletingPathExtension().lastPathComponent
            try? fs.writeString(absolute, VocabularyFile.header(title: title) + "\n\n")
        }
        let relative = ObsidianLink.displayPath(vaultRoot: root, absolute: absolute)
        if let url = URL(string: ObsidianLink.open(vault: vault, file: relative, blockID: nil)) {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func toggleConceptMarkers(_ sender: Any?) {
        session.showConceptMarkers.toggle()
        session.publishAnnotationsChanged()
        session.onSaveVaultState?()
    }

    @objc func copyCitation(_ sender: Any?) {
        session.withSelection { [weak self] in
            guard let self, let text = self.session.copyCitation() else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    // MARK: - Menu Validation & Vault Linking

    @objc func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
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
        case #selector(toggleConceptMarkers(_:)): menuItem.state = session.showConceptMarkers ? .on : .off
        case #selector(showMarginNotes(_:)): menuItem.state = session.showMarginNotes ? .on : .off
        case #selector(toggleReadAloud(_:)): menuItem.state = isTTSPresented ? .on : .off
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

    @objc func openVaultFolder(_ sender: Any?) {
        guard let folder = session.bookFolder else { return }
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder)
    }

    @objc func pauseVault(_ sender: Any?) {
        session.vaultEnabled.toggle()
        session.onSaveVaultState?()
    }

    @objc func linkVaultFolder(_ sender: Any?) {
        if session.usesVault {
            var paths = UserDefaults.standard.stringArray(forKey: "reader.unlinkedVaults") ?? []
            if !paths.contains(session.bookURL.path) { paths.append(session.bookURL.path) }
            UserDefaults.standard.set(paths, forKey: "reader.unlinkedVaults")
            session.package.state.vaultBookFolder = nil
            storeVaultLink(nil)
            session.notice = "Unlinked. Reopen the book to use the sidecar."
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Link"
        panel.begin { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            let fs = LocalFileSystem()
            switch VaultFinder.resolve(bookPath: self.session.bookURL.path, linkedFolder: url.path, fs: fs) {
            case .vault(let location):
                self.session.package.state.vaultBookFolder = location.bookFolder
                self.storeVaultLink(location.bookFolder)
                self.mergeSidecarIntoVault(location)
                var paths = UserDefaults.standard.stringArray(forKey: "reader.unlinkedVaults") ?? []
                paths.removeAll { $0 == self.session.bookURL.path }
                UserDefaults.standard.set(paths, forKey: "reader.unlinkedVaults")
                self.session.notice = "Linked to \(location.bookFolder). Reopen the book to write there."
            case .missingLink, .none:
                self.session.notice = "That folder is not inside an Obsidian vault."
            }
        }
    }

    private func storeVaultLink(_ folder: String?) {
        let fs = LocalFileSystem()
        var index = LibraryIndex.load(from: AppPaths.indexFile, fs: fs)
        if let row = index.documents.firstIndex(where: { $0.bookPath == session.bookURL.path }) {
            index.documents[row].vaultBookFolder = folder
            try? index.save(to: AppPaths.indexFile, fs: fs)
        }
    }

    private func mergeSidecarIntoVault(_ location: VaultLocation) {
        session.flushNoteBodies()
        let fs = LocalFileSystem()
        let directory = VaultPaths.notesDirectory(bookFolder: location.bookFolder, settings: VaultBookSettings.load(bookFolder: location.bookFolder, fs: fs))
        try? fs.createDirectory(directory)
        let name = ChapterFiles.notesFile(chapter: ChapterFiles.number(in: session.sectionTitle), bookTitle: session.bookURL.deletingPathExtension().lastPathComponent)
        let path = Paths.join(directory, name)
        let existing = (try? fs.readString(path)) ?? ""
        let merged = VaultAnnotationSync.mergeSidecarOnce(existing: existing, bookPath: session.bookURL.path, annotations: session.annotations)
        if merged != existing { try? fs.writeString(path, merged) }
    }

    func offerVaultSave() {
        guard session.usesVault, session.vaultLoose, !session.vaultEnabled else { return }
        let key = "reader.vaultOffer." + session.bookURL.path
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        // Never run a modal event loop from windowDidBecomeKey.
        DispatchQueue.main.async { [weak self] in
            self?.presentVaultSaveOffer()
        }
    }

    private func presentVaultSaveOffer() {
        guard session.usesVault, session.vaultLoose, !session.vaultEnabled else { return }
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "This file is in your Obsidian vault"
        alert.informativeText = "Save notes into \(session.bookFolder ?? "the book folder")?"
        alert.addButton(withTitle: "Save to Vault")
        alert.addButton(withTitle: "Not Now")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.session.vaultEnabled = true
            self?.session.onSaveVaultState?()
        }
    }

    func showTipStrip() {
        guard !UserDefaults.standard.bool(forKey: "reader.didShowTips"), let content = window?.contentView else { return }
        UserDefaults.standard.set(true, forKey: "reader.didShowTips")
        let label = NSTextField(labelWithString: "Select text to highlight · ⇧⌘N adds a note · ⌥⌘4 shows them all")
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
