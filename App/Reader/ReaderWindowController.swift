import AppKit
import ReaderCore
import SwiftUI
import UniformTypeIdentifiers

final class ReaderWindowController: NSWindowController, NSToolbarDelegate, NSWindowDelegate, NSSearchFieldDelegate, NSMenuDelegate, NSMenuItemValidation {
    struct ReadingPane {
        enum Content {
            case pdf(PDFContainerViewController)
            case web(WebDocumentContainerViewController)
        }

        var document: ReaderDocument?
        let session: ReaderSession
        let content: Content

        var controller: any ReadingPaneContent {
            switch content {
            case .pdf(let vc): return vc
            case .web(let vc): return vc
            }
        }

        var viewController: NSViewController { controller }

        var pdf: PDFContainerViewController? {
            if case .pdf(let vc) = content { return vc }
            return nil
        }

        var web: WebDocumentContainerViewController? {
            if case .web(let vc) = content { return vc }
            return nil
        }
    }

    var readingPanes: [ReadingPane] = []
    var boundSessions = Set<ObjectIdentifier>()
    var displayedSessionID: ObjectIdentifier

    /// The book of the pane that currently has the accent border, or `nil` after the window closes.
    var session: ReaderSession? {
        guard !readingPanes.isEmpty else { return nil }
        let index = min(max(paneHost.activeIndex, 0), readingPanes.count - 1)
        return readingPanes[index].session
    }

    let split = NSSplitViewController()
    var inspectorObservation: NSKeyValueObservation?
    let sidebarHost: NSHostingController<SidebarView>
    let panelHost: NSHostingController<RightPanelView>
    let paneHost = PaneHostController()
    private(set) var folioView: NSHostingView<ReadingFolio>?

    func updateFolio(_ book: ReaderSession) {
        let folio = ReadingFolio(session: book, controller: { [weak self] in self })
        if let folioView {
            folioView.rootView = folio
        } else {
            let strip = NSHostingView(rootView: folio)
            strip.sizingOptions = []
            paneHost.installFolio(strip)
            folioView = strip
        }
    }
    var paneChord = false
    var activePaneController: (any ReadingPaneContent)? {
        guard readingPanes.indices.contains(paneHost.activeIndex) else { return nil }
        return readingPanes[paneHost.activeIndex].controller
    }
    var pdfController: PDFContainerViewController? {
        guard readingPanes.indices.contains(paneHost.activeIndex) else { return nil }
        return readingPanes[paneHost.activeIndex].pdf
    }
    var webController: WebDocumentContainerViewController? {
        guard readingPanes.indices.contains(paneHost.activeIndex) else { return nil }
        return readingPanes[paneHost.activeIndex].web
    }
    var keyMonitor: Any?
    var sidebarItem: NSSplitViewItem?
    var panelItem: NSSplitViewItem?
    var slideshowTimer: Timer?
    var markPause: Timer?
    var markOverlay: NSHostingController<MarkJumpOverlay>?
    var imageLightbox: ImageLightboxViewController?
    var isImageLightboxPresented: Bool { imageLightbox != nil }
    var reappliedSavedFrame = false
    let notePopover = NotePopoverController()
    let selectionBar = SelectionBarController()
    var previousSidebar: SidebarMode = .thumbnails
    let toastView = PassThroughView()
    let toastLabel = NSTextField(labelWithString: "")
    var toastBottom: NSLayoutConstraint?
    let tts = TTSEngine()
    lazy var ttsPlayer = TTSPlayerHost(pane: paneHost.view)
    /// Where playback last started, so selecting somewhere else jumps instead of closing.
    var ttsStartKey: TTSStartKey?
    var appearanceObservation: NSKeyValueObservation?
    /// This book's vault settings, shown as a sheet from Tools and the toolbar's vault menu.
    var vaultSettingsSheet: NSWindow?

    init(session: ReaderSession) {
        let pane = Self.makePane(session: session, document: nil, publishes: true)
        readingPanes = [pane]
        displayedSessionID = ObjectIdentifier(session)
        sidebarHost = NSHostingController(rootView: SidebarView(session: session))
        panelHost = NSHostingController(rootView: RightPanelView(session: session))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 840),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.backgroundColor = ReaderCardPalette.paper
        window.titleVisibility = .visible
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .automatic
        super.init(window: window)
        paneHost.adopt(readingPanes[0].viewController)
        window.delegate = self
        window.minSize = NSSize(width: 720, height: 480)
        updateFolio(session)
        configureSplit()
        configureToolbar()
        installToast()
        installMonitor()
        configureReadAloud()
        applyChrome()
        // Last: setting `contentViewController` in configureSplit resizes the window to the
        // split view's own size, so a frame applied before it is lost.
        restoreWindowFrame(window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        slideshowTimer?.invalidate()
        markPause?.invalidate()
        inspectorObservation = nil
        appearanceObservation = nil
    }

    /// Called once the document has adopted this window.
    func attachHostDocument() {
        guard let doc = document as? ReaderDocument, !readingPanes.isEmpty else { return }
        readingPanes[0].document = doc
        if let target = doc.session ?? session {
            bind(target)
        }
    }

    func shows(_ session: ReaderSession) -> Bool {
        readingPanes.contains { $0.session === session }
    }

    static func controller(for session: ReaderSession) -> ReaderWindowController? {
        if let key = NSApp.keyWindow?.windowController as? ReaderWindowController, key.shows(session) {
            return key
        }
        for window in NSApp.windows {
            if let controller = window.windowController as? ReaderWindowController, controller.shows(session) {
                return controller
            }
        }
        return NSApp.keyWindow?.windowController as? ReaderWindowController
    }

    /// Lands a `reader://` link once the PDF or EPUB view can move.
    func applyPendingLink() {
        for pane in readingPanes {
            pane.controller.consumePendingJump()
        }
    }

    func consumePendingJump() {
        applyPendingLink()
    }

    private func configureSplit() {
        let sidebar = NSSplitViewItem(sidebarWithViewController: sidebarHost)
        sidebar.minimumThickness = 180
        sidebar.maximumThickness = 280
        sidebar.canCollapse = true
        // Full-height sidebar draws under the title bar, beside the traffic lights.
        sidebar.allowsFullHeightLayout = true
        sidebarHost.view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let content = NSSplitViewItem(viewController: paneHost)
        content.minimumThickness = 320
        content.allowsFullHeightLayout = true
        let inspector = NSSplitViewItem(inspectorWithViewController: panelHost)
        inspector.minimumThickness = 280
        inspector.maximumThickness = 380
        inspector.canCollapse = true
        inspector.allowsFullHeightLayout = true
        split.splitView.dividerStyle = .thin
        split.addSplitViewItem(sidebar)
        split.addSplitViewItem(content)
        split.addSplitViewItem(inspector)
        sidebarItem = sidebar
        panelItem = inspector
        inspectorObservation = inspector.observe(\.isCollapsed, options: [.new]) { [weak self] item, _ in
            guard let self, let session = self.session else { return }
            session.panelVisible = !item.isCollapsed
            session.package.state.panelVisible = session.panelVisible
        }
        window?.contentViewController = split
    }

    private func installToast() {
        guard let content = window?.contentView else { return }
        toastView.wantsLayer = true
        toastView.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.82).cgColor
        toastView.layer?.cornerRadius = 8
        toastView.translatesAutoresizingMaskIntoConstraints = false
        toastView.isHidden = true
        toastLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        toastLabel.textColor = .white
        toastLabel.alignment = .center
        toastLabel.drawsBackground = false
        toastLabel.isBezeled = false
        toastLabel.isEditable = false
        toastLabel.translatesAutoresizingMaskIntoConstraints = false
        toastView.addSubview(toastLabel)
        content.addSubview(toastView)
        let bottom = toastView.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -32)
        toastBottom = bottom
        NSLayoutConstraint.activate([
            toastLabel.leadingAnchor.constraint(equalTo: toastView.leadingAnchor, constant: 14),
            toastLabel.trailingAnchor.constraint(equalTo: toastView.trailingAnchor, constant: -14),
            toastLabel.topAnchor.constraint(equalTo: toastView.topAnchor, constant: 8),
            toastLabel.bottomAnchor.constraint(equalTo: toastView.bottomAnchor, constant: -8),
            toastView.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            bottom,
        ])
    }

    func presentToast(_ text: String?) {
        let message = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !message.isEmpty else {
            toastView.isHidden = true
            return
        }
        toastLabel.stringValue = message
        toastView.isHidden = false
        window?.contentView?.addSubview(toastView, positioned: .above, relativeTo: nil)
    }

    private func installMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            guard let self, event.window === self.window, let session = self.session else { return event }
            if event.type == .leftMouseDown {
                if !self.isImageLightboxPresented {
                    self.focusPane(at: self.notePopover.ownerPoint(at: event.locationInWindow) ?? event.locationInWindow)
                }
                return event
            }
            if let lightbox = self.imageLightbox {
                if lightbox.handleKeyEvent(event) { return nil }
                // Absorb plain navigation/mark keys while viewing an enlarged image.
                if event.modifierFlags.isDisjoint(with: [.command, .option, .control]) { return nil }
                return event
            }
            if self.handlePaneChord(event) { return nil }
            // Read before dismissing: an Escape that closes the bar leaves the player open.
            let selectionBarWasShowing = self.selectionBar.isShowing
            if event.keyCode == 53 {
                self.dismissSelectionBar()
                if self.activePaneController?.dismissLookupIfShown() == true {
                    return nil
                }
                if self.notePopover.handleEscape() { return nil }
                if self.activePaneController?.isFindVisible == true {
                    self.activePaneController?.dismissFind()
                    return nil
                }
                if session.sidebar == .searchResults {
                    session.sidebar = session.sidebarBeforeSearch ?? .thumbnails
                    session.searchHits = []
                    self.applyChrome()
                    return nil
                }
                if session.isAskInFlight {
                    session.stopAsk()
                    return nil
                }
            }
            if self.slideshowTimer != nil, event.keyCode == 53 {
                self.stopSlideshow()
                return nil
            }
            let plain = event.modifierFlags.isDisjoint(with: [.command, .option, .control])
            // A focused button takes Space itself (Full Keyboard Access).
            if event.keyCode == 49, plain, self.isControlFocused { return event }
            self.noteNavigationKey(event)
            // Space belongs to the player only while it is open; otherwise it scrolls.
            if event.keyCode == 49, plain, self.isTTSPresented, !self.isTextInputFocused {
                if !event.isARepeat { self.tts.togglePlayPause() }
                return nil
            }
            // In Silent Visual Pacer mode, Left/Right arrows jump sentence-by-sentence cleanly.
            if (event.keyCode == 123 || event.keyCode == 124), plain,
               self.isTTSPresented, self.tts.state.mode == .pacer, !self.isTextInputFocused {
                self.tts.stepSentence(delta: event.keyCode == 123 ? -1 : 1)
                return nil
            }
            let position = self.activePaneController?.currentPosition() ?? ReadingPosition(page: session.page, zoom: session.zoom)
            let handled = session.handleMarkEvent(event, documentFocused: true, position: position)
            if let url = handled.otherBook {
                self.openBookInOtherPane(url: url, position: handled.jump)
                return nil
            }
            self.noteMarkChord(event, consumed: handled.consumed, jumped: handled.jump != nil)
            if handled.consumed {
                if let jump = handled.jump {
                    self.reveal(jump)
                }
                return nil
            }
            // Last in line, after the search results, slideshow, and mark chords above.
            if event.keyCode == 53, plain, self.tts.isActive, !selectionBarWasShowing, !self.isTextInputFocused {
                self.tts.stop()
                return nil
            }
            return event
        }
    }

    private func noteMarkChord(_ event: NSEvent, consumed: Bool, jumped: Bool) {
        let character = event.characters ?? ""
        if jumped || event.keyCode == 53 {
            hideMarkOverlay()
            return
        }
        guard consumed, character == "`" || character == "'" else {
            if consumed { hideMarkOverlay() }
            return
        }
        markPause?.invalidate()
        markPause = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            self?.showMarkOverlay()
        }
    }

    private func showMarkOverlay() {
        guard markOverlay == nil, let session, let content = window?.contentView else { return }
        let host = NSHostingController(rootView: MarkJumpOverlay(session: session, jump: { [weak self] mark in
            self?.jumpFromOverlay(mark)
        }, close: { [weak self] in
            self?.hideMarkOverlay()
        }))
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.wantsLayer = true
        host.view.layer?.cornerRadius = 10
        content.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            host.view.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            host.view.widthAnchor.constraint(equalToConstant: 320),
        ])
        markOverlay = host
    }

    private func jumpFromOverlay(_ mark: MarkEntry) {
        hideMarkOverlay()
        guard let session else { return }
        if mark.scope == .global, mark.bookFingerprint != session.fingerprint, let path = mark.bookPath {
            openBookInOtherPane(url: URL(fileURLWithPath: path), position: mark.position)
            return
        }
        reveal(mark.position)
    }

    func presentImageLightbox(_ content: LightboxImageContent) {
        guard let host = window?.contentView else { return }
        dismissSelectionBar()
        activePaneController?.dismissLookupIfShown()
        dismissImageLightbox()

        let controller = ImageLightboxViewController(content: content) { [weak self] in
            self?.dismissImageLightbox()
        }
        controller.view.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(controller.view, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            controller.view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            controller.view.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            controller.view.topAnchor.constraint(equalTo: host.topAnchor),
            controller.view.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
        imageLightbox = controller
        window?.makeFirstResponder(controller.view)
    }

    func dismissImageLightbox() {
        guard let controller = imageLightbox else { return }
        imageLightbox = nil
        controller.tearDown()
        controller.view.removeFromSuperview()
        if let webView = webController?.webView {
            window?.makeFirstResponder(webView)
        } else if let pdfView = pdfController?.pdfView {
            window?.makeFirstResponder(pdfView)
        }
    }

    private func hideMarkOverlay() {
        markPause?.invalidate()
        markPause = nil
        markOverlay?.view.removeFromSuperview()
        markOverlay = nil
    }

    private func restoreWindowFrame(_ window: NSWindow) {
        if let session, session.hasSavedViewState, let frame = session.package.state.windowFrame {
            let rect = NSRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height)
            guard rect.width > 400, rect.height > 300 else { return }
            // A saved frame is exact; don't let showWindow offset it from other open windows.
            shouldCascadeWindows = false
            window.setFrame(rect, display: false)
            return
        }
        let maxSize = window.screen?.visibleFrame.size ?? NSScreen.main?.visibleFrame.size ?? NSSize(width: 1280, height: 840)
        let target = NSSize(width: min(1280, maxSize.width), height: min(840, maxSize.height))
        if window.frame.width < target.width || window.frame.height < target.height {
            window.setContentSize(target)
        }
    }

    private func storeWindowFrame() {
        guard let session, let frame = window?.frame else { return }
        session.noteWindowFrame(x: frame.origin.x, y: frame.origin.y, width: frame.width, height: frame.height)
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let session else { return }
        if !reappliedSavedFrame {
            reappliedSavedFrame = true
            if let window { restoreWindowFrame(window) }
            offerVaultSave()
            showTipStrip()
        }
        if otherWindowShows(session) { activateCurrentPane() }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let session, otherWindowShows(session) else { return }
        for pane in readingPanes {
            pane.controller.publishesPosition = false
        }
    }

    func windowDidResize(_ notification: Notification) {
        pdfController?.applyFittingScale()
        if let width = window?.frame.width {
            paneHost.stackForWindowWidth(width)
        }
        storeWindowFrame()
    }

    func windowDidMove(_ notification: Notification) {
        storeWindowFrame()
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        pdfController?.applyFittingScale(force: true)
        storeWindowFrame()
        session?.saveViewNow()
    }

    func windowWillClose(_ notification: Notification) {
        tts.stop()
        tts.onToast = nil
        tts.onStateChange = nil
        tts.bridge = nil
        dismissSelectionBar()
        dismissImageLightbox()
        hideMarkOverlay()
        storeWindowFrame()
        flushPendingEdits()
        for pane in readingPanes {
            pane.controller.tearDown()
            pane.session.cancelPendingViewStateSave()
            pane.session.detachPresenter(self)
        }
        readingPanes.removeAll()
        boundSessions.removeAll()
        inspectorObservation = nil
        appearanceObservation = nil
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        slideshowTimer?.invalidate()
        slideshowTimer = nil
        markPause?.invalidate()
        markPause = nil
        sidebarItem = nil
        panelItem = nil
        window?.delegate = nil
        window?.toolbar?.delegate = nil
        window?.toolbar = nil
        folioView = nil
        window?.contentViewController = nil
    }

    /// Saves the open note, view state, and anything still scheduled, before returning.
    func flushPendingEdits() {
        for pane in readingPanes {
            pane.controller.capturePositionForSave()
        }
        notePopover.closeIfShown()
        session?.flushAllPendingEdits()
        let host = document
        var closing = Set<ObjectIdentifier>()
        for pane in readingPanes {
            guard let doc = pane.document, doc !== host else { continue }
            let id = ObjectIdentifier(doc)
            guard closing.insert(id).inserted, !otherWindowShows(pane.session) else { continue }
            pane.session.flushAllPendingEdits()
            doc.saveForPaneClose()
        }
    }

    func applyChrome() {
        guard let session else { return }
        let contact = session.sidebar == .contactSheet
        let animate = window?.isVisible == true && window?.inLiveResize == false
        ReaderMotion.slide(sidebarItem, collapsed: session.sidebar == .hidden || contact, visible: animate)
        ReaderMotion.slide(panelItem, collapsed: !session.panelVisible, visible: animate)
        if let toolbar = window?.toolbar {
            let sync = toolbar.items.firstIndex { $0.itemIdentifier == .syncStatus }
            if let sync, !session.supportsSync { toolbar.removeItem(at: sync) }
            if session.supportsSync, sync == nil {
                let divider = toolbar.items.firstIndex { $0.itemIdentifier == .vault || $0.itemIdentifier == .inspectorTrackingSeparator }
                toolbar.insertItem(withItemIdentifier: .syncStatus, at: divider ?? toolbar.items.count)
            }
            let vault = toolbar.items.firstIndex { $0.itemIdentifier == .vault }
            if let vault, !session.usesVault { toolbar.removeItem(at: vault) }
            if session.usesVault, vault == nil {
                let divider = toolbar.items.firstIndex { $0.itemIdentifier == .inspectorTrackingSeparator }
                toolbar.insertItem(withItemIdentifier: .vault, at: divider ?? toolbar.items.count)
            }
            if session.isPDF, let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == .appearance }) {
                toolbar.removeItem(at: index)
            } else if !session.isPDF, !toolbar.items.contains(where: { $0.itemIdentifier == .appearance }) {
                let zoom = toolbar.items.firstIndex(where: { $0.itemIdentifier == .zoomIn }) ?? toolbar.items.count - 1
                toolbar.insertItem(withItemIdentifier: .appearance, at: min(zoom + 1, toolbar.items.count))
            }
        }
        paneHost.showFolio(!contact && !isTTSPresented)
        activePaneController?.setContactSheet(contact)
        ttsPlayer.bringToFront()
        updateTTSTheme()
    }

    func reveal(_ position: ReadingPosition) {
        activePaneController?.reveal(position)
    }

    private var isControlFocused: Bool {
        guard let focused = window?.firstResponder as? NSView else { return false }
        return focused is NSButton || (focused is NSControl && focused.isDescendant(of: ttsPlayer.view))
    }

    /// Arrow, Page Up/Down, Home, and End scroll a PDF without a live-scroll notification.
    private func noteNavigationKey(_ event: NSEvent) {
        let navigationKeys: Set<UInt16> = [115, 116, 119, 121, 123, 124, 125, 126]
        guard navigationKeys.contains(event.keyCode), let pdf = pdfController,
              let focused = window?.firstResponder as? NSView, focused.isDescendant(of: pdf.pdfView) else { return }
        pdf.noteUserNavigation()
    }

    private var isTextInputFocused: Bool {
        // Search fields, note editors, and any other field share an editable text view.
        (window?.firstResponder as? NSText)?.isEditable == true
    }
}

final class PassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
