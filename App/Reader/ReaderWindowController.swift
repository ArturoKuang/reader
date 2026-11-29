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

    /// The book of the pane that currently has the accent border.
    var session: ReaderSession {
        let index = min(max(paneHost.activeIndex, 0), max(readingPanes.count - 1, 0))
        return readingPanes[index].session
    }

    let split = NSSplitViewController()
    var searchItem: NSSearchToolbarItem?
    let findCountLabel: NSTextField = {
        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        return label
    }()
    var inspectorObservation: NSKeyValueObservation?
    let sidebarHost: NSHostingController<SidebarView>
    let panelHost: NSHostingController<RightPanelView>
    let paneHost = PaneHostController()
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
    var reappliedSavedFrame = false
    let notePopover = NotePopoverController()
    let selectionBar = SelectionBarController()
    var previousSidebar: SidebarMode = .thumbnails
    let toastView = PassThroughView()
    let toastLabel = NSTextField(labelWithString: "")
    var toastBottom: NSLayoutConstraint?
    let tts = TTSEngine()
    lazy var ttsPlayer = TTSPlayerHost(pane: paneHost.view)
    /// The selection playback last started from, so a new one jumps instead of closing.
    var ttsStartSelection: String?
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
        window.titleVisibility = .visible
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .automatic
        super.init(window: window)
        paneHost.adopt(readingPanes[0].viewController)
        window.delegate = self
        window.minSize = NSSize(width: 720, height: 480)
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
        bind(doc.session ?? session)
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
        inspector.maximumThickness = 320
        inspector.canCollapse = true
        inspector.allowsFullHeightLayout = true
        split.splitView.dividerStyle = .thin
        split.addSplitViewItem(sidebar)
        split.addSplitViewItem(content)
        split.addSplitViewItem(inspector)
        sidebarItem = sidebar
        panelItem = inspector
        inspectorObservation = inspector.observe(\.isCollapsed, options: [.new]) { [weak self] item, _ in
            guard let self else { return }
            self.session.panelVisible = !item.isCollapsed
            self.session.package.state.panelVisible = self.session.panelVisible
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
            guard let self, event.window === self.window else { return event }
            if event.type == .leftMouseDown {
                self.focusPane(at: event.locationInWindow)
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
                if self.activePaneController?.isFindVisible == true {
                    self.activePaneController?.dismissFind()
                    return nil
                }
                if self.session.sidebar == .searchResults {
                    self.session.sidebar = self.session.sidebarBeforeSearch ?? .thumbnails
                    self.session.searchHits = []
                    self.applyChrome()
                    return nil
                }
            }
            if self.slideshowTimer != nil, event.keyCode == 53 {
                self.stopSlideshow()
                return nil
            }
            let plain = event.modifierFlags.isDisjoint(with: [.command, .option, .control])
            // Space belongs to the player only while it is open; otherwise it scrolls.
            if event.keyCode == 49, plain, self.isTTSPresented, !self.isTextInputFocused {
                if !event.isARepeat { self.tts.togglePlayPause() }
                return nil
            }
            let position = self.activePaneController?.currentPosition() ?? ReadingPosition(page: self.session.page, zoom: self.session.zoom)
            let handled = self.session.handleMarkEvent(event, documentFocused: true, position: position)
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
        guard markOverlay == nil, let content = window?.contentView else { return }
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
        if mark.scope == .global, mark.bookFingerprint != session.fingerprint, let path = mark.bookPath {
            openBookInOtherPane(url: URL(fileURLWithPath: path), position: mark.position)
            return
        }
        reveal(mark.position)
    }

    private func hideMarkOverlay() {
        markPause?.invalidate()
        markPause = nil
        markOverlay?.view.removeFromSuperview()
        markOverlay = nil
    }

    private func restoreWindowFrame(_ window: NSWindow) {
        guard session.hasSavedViewState, let frame = session.package.state.windowFrame else { return }
        let rect = NSRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height)
        guard rect.width > 400, rect.height > 300 else { return }
        // A saved frame is exact; don't let showWindow offset it from other open windows.
        shouldCascadeWindows = false
        window.setFrame(rect, display: false)
    }

    private func storeWindowFrame() {
        guard let frame = window?.frame else { return }
        session.noteWindowFrame(x: frame.origin.x, y: frame.origin.y, width: frame.width, height: frame.height)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if !reappliedSavedFrame {
            reappliedSavedFrame = true
            if let window { restoreWindowFrame(window) }
            offerVaultSave()
            showTipStrip()
        }
        if otherWindowShows(session) { activateCurrentPane() }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard otherWindowShows(session) else { return }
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
        session.saveViewNow()
    }

    func windowWillClose(_ notification: Notification) {
        tts.stop()
        dismissSelectionBar()
        hideMarkOverlay()
        storeWindowFrame()
        flushPendingEdits()
        for pane in readingPanes {
            pane.controller.tearDown()
            pane.session.detachPresenter(self)
        }
        boundSessions.removeAll()
    }

    /// Saves the open note, view state, and anything still scheduled, before returning.
    func flushPendingEdits() {
        pdfController?.capturePositionForSave()
        notePopover.closeIfShown()
        session.flushAllPendingEdits()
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
        let contact = session.sidebar == .contactSheet
        sidebarItem?.isCollapsed = session.sidebar == .hidden || contact
        panelItem?.isCollapsed = !session.panelVisible
        if let toolbar = window?.toolbar {
            if session.isPDF, let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == .appearance }) {
                toolbar.removeItem(at: index)
            } else if !session.isPDF, !toolbar.items.contains(where: { $0.itemIdentifier == .appearance }) {
                let zoom = toolbar.items.firstIndex(where: { $0.itemIdentifier == .zoomIn }) ?? toolbar.items.count - 1
                toolbar.insertItem(withItemIdentifier: .appearance, at: min(zoom + 1, toolbar.items.count))
            }
        }
        activePaneController?.setContactSheet(contact)
        ttsPlayer.bringToFront()
        updateTTSTheme()
    }

    func reveal(_ position: ReadingPosition) {
        activePaneController?.reveal(position)
    }

    // MARK: - Read Aloud

    var isTTSPresented: Bool { tts.state.isPresented }

    private var isTextInputFocused: Bool {
        // Search fields, note editors, and any other field share an editable text view.
        (window?.firstResponder as? NSText)?.isEditable == true
    }

    private func configureReadAloud() {
        pointReadAloudAtActivePane()
        tts.onToast = { [weak self] text in self?.session.showToast(text) }
        tts.onStateChange = { [weak self] state in self?.renderReadAloud(state) }
        let player = ttsPlayer.view
        player.fallbackTitle = session.bookURL.deletingPathExtension().lastPathComponent
        player.onClose = { [weak self] in self?.tts.stop() }
        player.onPlayPause = { [weak self] in self?.tts.togglePlayPause() }
        player.onSkip = { [weak self] seconds in self?.tts.skip(bySeconds: seconds) }
        player.onSeek = { [weak self] fraction in self?.tts.seek(toFraction: fraction) }
        player.onSelectSpeed = { [weak self] rate in self?.tts.setRateMultiplier(rate) }
        player.onSelectVoice = { [weak self] voice in self?.tts.setVoiceIdentifier(voice) }
        player.onSetFollow = { [weak self] follow in self?.tts.setAutoScroll(follow) }
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { self?.updateTTSTheme() }
        }
    }

    /// Read Aloud follows the active pane. A pane that is playing keeps the voice until it stops.
    func pointReadAloudAtActivePane() {
        guard !tts.isActive else { return }
        tts.bridge = activePaneController
        for pane in readingPanes {
            pane.web?.onTTSContentInvalidated = { [weak self, weak web = pane.web] in
                guard let self, self.tts.isActive, let web, self.tts.bridge === web else { return }
                self.tts.stop()
                self.session.showToast("Read Aloud stopped — the document changed")
            }
        }
        ttsPlayer.view.fallbackTitle = session.bookURL.deletingPathExtension().lastPathComponent
    }

    private func renderReadAloud(_ state: TTSEngineState) {
        // A closing pill keeps its last contents while it fades out.
        if state.isPresented { ttsPlayer.view.render(state) }
        guard state.isPresented != ttsPlayer.isVisible else { return }
        if state.isPresented { updateTTSTheme() }
        ttsPlayer.setVisible(state.isPresented)
        toastBottom?.animator().constant = state.isPresented ? -TTSEngine.bottomInset : -32
        updateReadAloudToolbarItem()
    }

    func updateTTSTheme() {
        let theme = session.isPDF ? nil : session.package.state.epubTheme
        let resolved: TTSPlayerTheme
        switch theme {
        case "night": resolved = .dark
        case "paper": resolved = .paper
        case "quiet": resolved = .light
        default:
            let systemDark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            resolved = tts.bridge?.preferredTTSAppearanceIsDark ?? systemDark ? .dark : .light
        }
        ttsPlayer.view.apply(theme: resolved)
    }

    func readAloudImage() -> NSImage? {
        let symbol = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Read Aloud")
        guard isTTSPresented else { return symbol }
        return symbol?.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [.controlAccentColor]))
    }

    private func updateReadAloudToolbarItem() {
        window?.toolbar?.items.first { $0.itemIdentifier == .listen }?.image = readAloudImage()
    }

    /// The selection that exists right now; `session.selection` can outlive it.
    private func withActiveSelection(_ body: @escaping (SelectionContext?) -> Void) {
        let capture = { [weak self] (active: Bool) in
            guard let self else { return }
            guard active else { return body(nil) }
            self.session.withSelection { [weak self] in body(self?.session.selection) }
        }
        if let web = webController {
            web.hasActiveSelection(completion: capture)
        } else {
            capture(pdfController?.hasActiveSelection ?? false)
        }
    }

    func startReading(from selection: SelectionContext?) {
        dismissSelectionBar()
        ttsStartSelection = selection?.text
        guard let selection else { return tts.open(from: .viewport) }
        // Locator indices are 0-based; Markdown has no page that maps onto its sections.
        let page = session.isMarkdown ? nil : (session.isPDF ? selection.page : session.page)
        tts.open(from: .selection(text: selection.text, prefix: selection.prefix, suffix: selection.suffix, pageOrSection: page.map { $0 - 1 }))
    }

    @objc func toggleReadAloud(_ sender: Any?) {
        withActiveSelection { [weak self] selection in
            guard let self else { return }
            if self.tts.isActive, selection == nil || selection?.text == self.ttsStartSelection {
                self.tts.stop()
            } else {
                self.startReading(from: selection)
            }
        }
    }

    @objc func readAloudFromSelection(_ sender: Any?) {
        withActiveSelection { [weak self] selection in
            guard let self else { return }
            guard let selection else { return self.session.showToast("Select some text to read from") }
            self.startReading(from: selection)
        }
    }
}

final class PassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
