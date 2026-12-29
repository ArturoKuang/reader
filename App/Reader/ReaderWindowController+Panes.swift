import AppKit
import ReaderCore
import UniformTypeIdentifiers

extension ReaderWindowController: ReaderSessionPresenting {
    @objc func openInOtherPane(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var types: [UTType] = [.pdf, .html]
        for ext in ["epub", "md", "markdown", "mdown"] {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        panel.allowedContentTypes = types
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.openBookInOtherPane(url: url, position: nil)
        }
    }

    func openBookInOtherPane(url: URL, position: ReadingPosition?) {
        if let existing = NSDocumentController.shared.document(for: url) as? ReaderDocument, let book = existing.session {
            place(session: book, document: existing, position: position)
            return
        }
        if let position {
            MarkOpenQueue.store(path: url.path, position: position)
        }
        ReaderDocument.openForPane(url: url) { [weak self] reader in
            guard let self, let reader, let book = reader.session else { return }
            self.place(session: book, document: reader, position: position)
        }
    }

    @objc func splitSideBySide(_ sender: Any?) { splitPane(sideBySide: true) }
    @objc func splitHorizontally(_ sender: Any?) { splitPane(sideBySide: false) }
    @objc func splitStacked(_ sender: Any?) { splitHorizontally(sender) }
    @objc func focusNextPane(_ sender: Any?) { focusRelativePane(backward: false) }
    @objc func focusPreviousPane(_ sender: Any?) { focusRelativePane(backward: true) }

    @objc func closePaneOrWindow(_ sender: Any?) {
        guard readingPanes.count > 1 else {
            window?.performClose(sender)
            return
        }
        let index = paneHost.activeIndex
        guard readingPanes.indices.contains(index) else { return }
        let closing = readingPanes[index]
        guard paneHost.closeActive() else { return }
        retire(closing)
        readingPanes.remove(at: index)
        releaseIfUnused(closing)
        activateCurrentPane()
    }

    func openInPane(id: String) {
        for pane in readingPanes {
            guard let item = pane.session.annotations.first(where: { $0.id == id || $0.highlight?.id == id || $0.note?.id == id }) else { continue }
            openInPane(item, session: pane.session, document: pane.document)
            return
        }
    }

    func openInPane(_ item: Annotation) {
        guard readingPanes.indices.contains(paneHost.activeIndex) else { return }
        let current = readingPanes[paneHost.activeIndex]
        openInPane(item, session: current.session, document: current.document)
    }

    private func openInPane(_ item: Annotation, session book: ReaderSession, document: ReaderDocument?) {
        guard let document else { return }
        place(session: book, document: document, position: item.readingPosition)
    }

    func splitPane(sideBySide: Bool) {
        guard readingPanes.indices.contains(paneHost.activeIndex) else { return }
        let current = readingPanes[paneHost.activeIndex]
        let pane = Self.makePane(session: current.session, document: current.document, publishes: false)
        readingPanes.append(pane)
        watchReadAloudContent(of: pane)
        paneHost.addPane(pane.viewController, sideBySide: sideBySide, windowWidth: window?.frame.width)
        if let pdf = pane.pdf, let active = current.pdf {
            let position = active.currentPosition()
            DispatchQueue.main.async { [weak pdf] in
                guard let pdf else { return }
                pdf.reveal(position)
                pdf.freezeLayout()
            }
        }
        for other in readingPanes where other.viewController !== current.viewController && other.viewController !== pane.viewController {
            other.controller.freezeLayout()
            other.controller.publishesPosition = false
        }
    }

    func focusRelativePane(backward: Bool) {
        paneHost.focusNext(backward: backward)
        activateCurrentPane()
    }

    func focusPane(at windowPoint: NSPoint) {
        guard let index = paneHost.index(at: windowPoint), index != paneHost.activeIndex else { return }
        paneHost.focus(at: index)
        activateCurrentPane()
    }

    func activateCurrentPane() {
        guard readingPanes.indices.contains(paneHost.activeIndex) else { return }
        for (index, pane) in readingPanes.enumerated() {
            let active = index == paneHost.activeIndex
            if !active { pane.controller.freezeLayout() }
            pane.controller.publishesPosition = active
            pane.controller.ownsFindSession = false
        }
        guard let activeSession = session else { return }
        let activeSessionID = ObjectIdentifier(activeSession)
        if displayedSessionID != activeSessionID {
            displayedSessionID = activeSessionID
            updateFolio(activeSession)
            sidebarHost.rootView = SidebarView(session: activeSession)
            panelHost.rootView = RightPanelView(session: activeSession)
            learningOverlay?.bind(session: activeSession)
        }
        adoptActiveDocument()
        pointReadAloudAtActivePane()
        for (index, pane) in readingPanes.enumerated() {
            let active = index == paneHost.activeIndex
            pane.controller.setPaneActive(active)
        }
        applyChrome()
        activePaneController?.publishCurrentPosition()
    }

    private func place(session book: ReaderSession, document: ReaderDocument, position: ReadingPosition?) {
        guard readingPanes.indices.contains(paneHost.activeIndex) else { return }
        document.registerWithSyncIfNeeded()
        bind(book)
        if let index = readingPanes.firstIndex(where: { $0.session === book && $0.viewController !== readingPanes[paneHost.activeIndex].viewController }) {
            show(position, in: readingPanes[index])
            return
        }
        if readingPanes.count > 1, let index = readingPanes.indices.first(where: { $0 != paneHost.activeIndex }) {
            let old = readingPanes[index]
            if old.session !== book {
                retire(old)
                let pane = Self.makePane(session: book, document: document, publishes: false)
                readingPanes[index] = pane
                watchReadAloudContent(of: pane)
                paneHost.replace(at: index, with: pane.viewController)
                releaseIfUnused(old)
            }
            show(position, in: readingPanes[index])
            return
        }
        let pane = Self.makePane(session: book, document: document, publishes: false)
        readingPanes.append(pane)
        watchReadAloudContent(of: pane)
        paneHost.addPane(pane.viewController, sideBySide: true, windowWidth: window?.frame.width)
        show(position, in: pane)
    }

    private func show(_ position: ReadingPosition?, in pane: ReadingPane) {
        let fallback = ReadingPosition(page: pane.session.page, scrollY: pane.session.package.state.scrollY, zoom: pane.session.zoom)
        let target = position ?? fallback
        DispatchQueue.main.async {
            pane.controller.showInPane(target)
        }
    }

    private func releaseIfUnused(_ pane: ReadingPane) {
        if !shows(pane.session) {
            pane.session.detachPresenter(self)
            boundSessions.remove(ObjectIdentifier(pane.session))
        }
        guard let document = pane.document else { return }
        guard !shows(pane.session), !otherWindowShows(pane.session) else { return }
        if self.document === document, let replacement = readingPanes.compactMap(\.document).first(where: { $0 !== document }) {
            adopt(replacement)
        }
        if self.document === document {
            document.removeWindowController(self)
        }
        document.saveForPaneClose()
    }

    /// Frees what a pane removed from this window still holds.
    private func retire(_ pane: ReadingPane) {
        if let bridge = tts.bridge, bridge === (pane.pdf as TTSDocumentBridge?) || bridge === (pane.web as TTSDocumentBridge?) {
            tts.stop()
            tts.bridge = nil
        }
        helpCard.tearDown(ifIn: pane.controller)
        pane.controller.tearDown()
    }

    private func adoptActiveDocument() {
        guard readingPanes.indices.contains(paneHost.activeIndex),
              let doc = readingPanes[paneHost.activeIndex].document else { return }
        adopt(doc)
    }

    private func adopt(_ document: ReaderDocument) {
        guard self.document !== document else {
            session?.undoManager = document.undoManager
            document.refreshSubtitle()
            return
        }
        self.document?.removeWindowController(self)
        document.addWindowController(self)
        window?.isDocumentEdited = document.isDocumentEdited
        session?.undoManager = document.undoManager
        document.refreshSubtitle()
    }

    func otherWindowShows(_ session: ReaderSession) -> Bool {
        for case let reader as ReaderDocument in NSDocumentController.shared.documents {
            for controller in reader.windowControllers {
                guard let window = controller as? ReaderWindowController, window !== self else { continue }
                if window.shows(session) { return true }
            }
        }
        return false
    }

    func bind(_ session: ReaderSession) {
        guard boundSessions.insert(ObjectIdentifier(session)).inserted else { return }
        session.attachPresenter(self)
    }

    static func makePane(session: ReaderSession, document: ReaderDocument?, publishes: Bool) -> ReadingPane {
        if session.isPDF {
            let pdf = PDFContainerViewController(session: session)
            pdf.publishesPosition = publishes
            pdf.ownsFindSession = false
            return ReadingPane(document: document, session: session, content: .pdf(pdf))
        }
        let web = WebDocumentContainerViewController(session: session)
        web.publishesPosition = publishes
        web.ownsFindSession = false
        return ReadingPane(document: document, session: session, content: .web(web))
    }

    func handlePaneChord(_ event: NSEvent) -> Bool {
        if AppShortcuts.matches(.focusNextPane, event: event) {
            focusRelativePane(backward: false)
            paneChord = false
            return true
        }
        if AppShortcuts.matches(.focusPreviousPane, event: event) {
            focusRelativePane(backward: true)
            paneChord = false
            return true
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers ?? ""
        if flags.contains(.control), !flags.contains(.command), key.lowercased() == "w" {
            paneChord = true
            return true
        }
        guard paneChord else { return false }
        paneChord = false
        switch key {
        case "v": splitPane(sideBySide: true)
        case "s": splitPane(sideBySide: false)
        case "w": focusRelativePane(backward: false)
        case "W": focusRelativePane(backward: true)
        case "q": closePaneOrWindow(nil)
        default: break
        }
        return true
    }

    // MARK: - ReaderSessionPresenting

    func isActivePresenter(for target: ReaderSession) -> Bool {
        session === target && (window?.isKeyWindow == true || NSApp.keyWindow == nil)
    }

    func presenterLineInView(for target: ReaderSession) -> String? {
        readingPanes.first { $0.session === target && $0.controller.publishesPosition }?.controller.lineInView()
    }

    func presenterDidChangePage(for target: ReaderSession) {
        guard session === target else { return }
        activePaneController?.consumePendingJump()
    }

    func presenterDidChangeHistory(for target: ReaderSession) {
        guard session === target else { return }
        refreshHistoryButtons()
    }

    func presenterPresentToast(_ text: String?, for target: ReaderSession) {
        guard session === target else { return }
        presentToast(text)
    }

    func presenterPresentNote(_ id: String, for target: ReaderSession) {
        guard session === target else { return }
        presentNote(id)
    }

    func presenterLookUp(for target: ReaderSession) {
        guard session === target else { return }
        lookUpSelection()
    }

    func presenterRevealInObsidian(id: String?, for target: ReaderSession) {
        guard session === target else { return }
        revealObsidian(id: id)
    }

    func presenterDismissNoteEditors(_ tokens: [NoteEditToken], for target: ReaderSession) {
        notePopover.dismiss(ifEditing: tokens)
    }

    func presenterReadFromSelection(for target: ReaderSession) {
        guard session === target else { return }
        startReading(from: target.selection)
    }

    func presenterCaptureSelection(for target: ReaderSession, done: @escaping () -> Void) {
        guard session === target else { done(); return }
        if let web = webController {
            web.captureSelection(completion: done)
        } else {
            pdfController?.captureSelection()
            done()
        }
    }

    func presenterApplyChrome(for target: ReaderSession) {
        guard session === target else { return }
        applyChrome()
    }
}
