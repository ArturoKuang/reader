import AppKit
import ReaderCore
import SwiftUI
import UniformTypeIdentifiers

final class ReaderWindowController: NSWindowController, NSToolbarDelegate, NSWindowDelegate, NSSearchFieldDelegate, NSMenuDelegate, NSMenuItemValidation {
    private struct ReadingPane {
        var document: ReaderDocument?
        let session: ReaderSession
        let pdf: PDFContainerViewController?
        let web: WebDocumentContainerViewController?
        var viewController: NSViewController {
            if let pdf { return pdf }
            return web!
        }
    }

    private var readingPanes: [ReadingPane] = []
    private var boundSessions = Set<ObjectIdentifier>()
    /// The book of the pane that currently has the accent border.
    var session: ReaderSession {
        let index = min(max(paneHost.activeIndex, 0), max(readingPanes.count - 1, 0))
        return readingPanes[index].session
    }
    private let split = NSSplitViewController()
    private var searchItem: NSSearchToolbarItem?
    private let findCountLabel: NSTextField = {
        let label = NSTextField(labelWithString: "")
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        return label
    }()
    private var inspectorObservation: NSKeyValueObservation?
    private let sidebarHost: NSHostingController<SidebarView>
    private let panelHost: NSHostingController<RightPanelView>
    private let paneHost = PaneHostController()
    private var paneChord = false
    private var pdfController: PDFContainerViewController? {
        guard readingPanes.indices.contains(paneHost.activeIndex) else { return nil }
        return readingPanes[paneHost.activeIndex].pdf
    }
    private var webController: WebDocumentContainerViewController? {
        guard readingPanes.indices.contains(paneHost.activeIndex) else { return nil }
        return readingPanes[paneHost.activeIndex].web
    }
    private var keyMonitor: Any?
    private var sidebarItem: NSSplitViewItem?
    private var panelItem: NSSplitViewItem?
    private var slideshowTimer: Timer?
    private var markPause: Timer?
    private var markOverlay: NSHostingController<MarkJumpOverlay>?
    private var reappliedSavedFrame = false
    private let notePopover = NotePopoverController()
    private let selectionBar = SelectionBarController()
    private var previousSidebar: SidebarMode = .thumbnails
    private let toastView = PassThroughView()
    private let toastLabel = NSTextField(labelWithString: "")
    private var toastBottom: NSLayoutConstraint?
    private let tts = TTSEngine()
    private lazy var ttsPlayer = TTSPlayerHost(pane: paneHost.view)
    /// The selection playback last started from, so a new one jumps instead of closing.
    private var ttsStartSelection: String?
    private var appearanceObservation: NSKeyValueObservation?
    /// This book's vault settings, shown as a sheet from Tools and the toolbar's vault menu.
    private var vaultSettingsSheet: NSWindow?

    init(session: ReaderSession) {
        let pane = Self.makePane(session: session, document: nil, publishes: true)
        readingPanes = [pane]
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
            pane.pdf?.consumePendingJump()
            pane.web?.consumePendingJump()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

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

    private func configureToolbar() {
        let toolbar = NSToolbar(identifier: "ReaderToolbar")
        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        toolbar.displayMode = .iconOnly
        window?.toolbar = toolbar
        let indexes = toolbar.items.enumerated().compactMap { index, item in
            item.itemIdentifier == .search || item.itemIdentifier == .findCount ? index : nil
        }.reversed()
        for index in indexes {
            toolbar.removeItem(at: index)
        }
        for item in toolbar.items where item.itemIdentifier == .toggleInspector {
            item.toolTip = "Toggle Inspector (⌘I)"
        }
    }

    func toolbarWillAddItem(_ notification: Notification) {
        guard let item = notification.userInfo?["item"] as? NSToolbarItem else { return }
        if item.itemIdentifier == .toggleInspector {
            item.toolTip = "Toggle Inspector (⌘I)"
        }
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

    private func presentToast(_ text: String?) {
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
                if self.pdfController?.dismissLookupIfShown() == true || self.webController?.dismissLookupIfShown() == true {
                    return nil
                }
                if self.pdfController?.isFindVisible == true || self.webController?.isFindVisible == true {
                    self.pdfController?.dismissFind()
                    self.webController?.dismissFind()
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
            let position = self.pdfController?.currentPosition() ?? self.webController?.currentPosition() ?? ReadingPosition(page: self.session.page, zoom: self.session.zoom)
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
            pane.pdf?.publishesPosition = false
            pane.web?.publishesPosition = false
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
        storeWindowFrame()
        flushPendingEdits()
        for pane in readingPanes {
            pane.web?.tearDown()
        }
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

    func consumePendingJump() {
        applyPendingLink()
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
        pdfController?.setContactSheet(contact)
        webController?.setContactSheet(contact)
        ttsPlayer.bringToFront()
        updateTTSTheme()
    }

    func reveal(_ position: ReadingPosition) {
        if session.isPDF {
            pdfController?.reveal(position)
        } else {
            webController?.reveal(position)
        }
    }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        slideshowTimer?.invalidate()
    }

    // MARK: Read Aloud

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
    private func pointReadAloudAtActivePane() {
        guard !tts.isActive else { return }
        tts.bridge = (pdfController as TTSDocumentBridge?) ?? (webController as TTSDocumentBridge?)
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

    private func updateTTSTheme() {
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

    private func readAloudImage() -> NSImage? {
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

    private func startReading(from selection: SelectionContext?) {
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

    // MARK: Toolbar

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebarModes, .sidebarTrackingSeparator, .backForward, .highlight, .zoomOut, .zoomIn, .appearance, .listen, .flexibleSpace, .syncStatus, .vault, .inspectorTrackingSeparator, .toggleInspector]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebarModes, .sidebarTrackingSeparator, .backForward, .highlight, .zoomOut, .zoomIn, .appearance, .listen, .flexibleSpace, .syncStatus, .vault, .inspectorTrackingSeparator, .toggleInspector]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch itemIdentifier {
        case .sidebarModes:
            // Before the sidebar-tracking separator, so this capsule stays in the sidebar title bar.
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.view = sidebarModeControl()
            item.label = "Sidebar"
            item.toolTip = "Toggle Sidebar & Layout Options"
            return item
        case .backForward:
            // After the separator: its own capsule at the leading edge of the document.
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.view = backForwardControl()
            item.label = "History"
            item.toolTip = "Navigate Reading History"
            item.isNavigational = true
            return item
        case .sidebarTrackingSeparator:
            return nil
        case .appearance:
            guard !session.isPDF else { return nil }
            let item = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
            item.image = NSImage(systemSymbolName: "textformat.size", accessibilityDescription: "Appearance")
            item.label = "Appearance"
            item.toolTip = "Reading Appearance (Theme, Font, Spacing)"
            item.menu = appearanceMenu()
            return item
        case .listen:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.image = readAloudImage()
            item.action = #selector(toggleReadAloud(_:))
            item.target = self
            item.label = "Read Aloud"
            item.toolTip = "Read Aloud (⌥⌘R)"
            return item
        case .zoomIn:
            let zoom = NSToolbarItem(itemIdentifier: itemIdentifier)
            zoom.image = NSImage(systemSymbolName: "plus.magnifyingglass", accessibilityDescription: "Zoom In")
            zoom.action = #selector(zoomIn(_:))
            zoom.target = self
            zoom.label = "Zoom In"
            zoom.toolTip = "Zoom In (⌘+)"
            return zoom
        case .zoomOut:
            let zoom = NSToolbarItem(itemIdentifier: itemIdentifier)
            zoom.image = NSImage(systemSymbolName: "minus.magnifyingglass", accessibilityDescription: "Zoom Out")
            zoom.action = #selector(zoomOut(_:))
            zoom.target = self
            zoom.label = "Zoom Out"
            zoom.toolTip = "Zoom Out (⌘-)"
            return zoom
        case .highlight:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.view = highlightControl()
            item.label = "Highlight"
            item.toolTip = "Highlight Selected Text (⌃⌘H)"
            return item
        case .search:
            let item = NSSearchToolbarItem(itemIdentifier: itemIdentifier)
            item.searchField.placeholderString = "Find"
            item.searchField.target = self
            item.searchField.action = #selector(submitSearch(_:))
            item.searchField.delegate = self
            (item.searchField.cell as? NSActionCell)?.sendsActionOnEndEditing = false
            searchItem = item
            item.label = "Find"
            item.toolTip = "Find in Book (⌘F)"
            return item
        case .findCount:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.view = findCountLabel
            item.label = "Matches"
            return item
        case .syncStatus:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            let hosting = NSHostingView(rootView: SyncStatusChipView())
            hosting.sizingOptions = [.intrinsicContentSize]
            item.view = hosting
            item.isBordered = true
            item.label = "Sync"
            item.paletteLabel = "Sync"
            item.toolTip = "TailDrive Sync Status"
            return item
        case .vault:
            let item = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
            let writing = session.usesVault && session.vaultEnabled
            let symbol = NSImage(systemSymbolName: "link", accessibilityDescription: "Vault")
            if writing, let symbol {
                item.image = symbol.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [.controlAccentColor]))
            } else {
                item.image = symbol
            }
            item.title = session.vaultName ?? "Vault"
            item.label = "Vault"
            item.toolTip = session.usesVault
                ? "Obsidian Vault (\(session.vaultName ?? "Vault")) — Reveal notes or configure vault"
                : "Not linked to an Obsidian vault"
            item.menu = vaultMenu()
            item.isEnabled = session.usesVault
            return item
        case .toggleInspector, .inspectorTrackingSeparator:
            return nil
        default:
            return nil
        }
    }

    private func sidebarModeControl() -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.segmentCount = 2
        control.trackingMode = .momentary
        control.segmentStyle = .separated
        control.setImage(NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: "Toggle sidebar"), forSegment: 0)
        let chevron = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Sidebar options")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold))
        control.setImage(chevron, forSegment: 1)
        control.setWidth(32, forSegment: 0)
        control.setWidth(22, forSegment: 1)
        control.setToolTip("Toggle Sidebar (⌥⌘1)", forSegment: 0)
        control.setToolTip("Sidebar & Page Layout Options", forSegment: 1)
        control.target = self
        control.action = #selector(sidebarSegmentClicked(_:))
        return control
    }

    private func highlightControl() -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.segmentCount = 2
        control.trackingMode = .momentary
        control.segmentStyle = .separated
        control.setImage(NSImage(systemSymbolName: "highlighter", accessibilityDescription: "Highlight"), forSegment: 0)
        control.setImage(NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Highlight color"), forSegment: 1)
        control.setWidth(32, forSegment: 0)
        control.setWidth(18, forSegment: 1)
        control.setToolTip("Highlight Selection with Last Color (⌃⌘H)", forSegment: 0)
        control.setToolTip("Choose Highlight Color or Remove Highlight", forSegment: 1)
        control.target = self
        control.action = #selector(highlightSegment(_:))
        return control
    }

    @objc private func highlightSegment(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 0 {
            highlightLast(sender)
            return
        }
        let menu = NSMenu()
        for index in 1...6 {
            let item = NSMenuItem(title: HighlightCallout.name(for: index).capitalized, action: #selector(highlightFromMenu(_:)), keyEquivalent: "")
            item.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: item.title)?.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [ReaderColor.nsColor(index)]))
            item.target = self
            item.tag = index
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let remove = NSMenuItem(title: "Remove Highlight", action: #selector(removeHighlightUnderSelection(_:)), keyEquivalent: "")
        remove.target = self
        menu.addItem(remove)
        let origin = NSPoint(x: sender.width(forSegment: 0), y: sender.bounds.minY)
        menu.popUp(positioning: nil, at: origin, in: sender)
    }

    @objc private func highlightFromMenu(_ sender: NSMenuItem) { highlight(sender.tag) }

    @objc private func removeHighlightUnderSelection(_ sender: Any?) {
        if let id = session.lastAnnotationHit {
            session.removeAnnotationCompletely(id: id)
        }
    }

    private func backForwardControl() -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.segmentCount = 2
        control.trackingMode = .momentary
        control.segmentStyle = .separated
        control.setImage(NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back"), forSegment: 0)
        control.setImage(NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Forward"), forSegment: 1)
        control.setWidth(36, forSegment: 0)
        control.setWidth(36, forSegment: 1)
        control.setToolTip("Go Back (⌘[)", forSegment: 0)
        control.setToolTip("Go Forward (⌘])", forSegment: 1)
        control.target = self
        control.action = #selector(backForwardClicked(_:))
        return control
    }

    @objc private func sidebarSegmentClicked(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 0 {
            toggleSidebar(sender)
            return
        }
        let menu = sidebarMenu()
        let origin = NSPoint(x: sender.width(forSegment: 0), y: sender.isFlipped ? sender.bounds.maxY : sender.bounds.minY)
        menu.popUp(positioning: nil, at: origin, in: sender)
    }

    @objc private func backForwardClicked(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 0 {
            goBack(sender)
        } else {
            goForward(sender)
        }
    }

    private func sidebarMenu() -> NSMenu {
        let menu = NSMenu()
        let entries: [(String, Selector, SidebarMode?)] = [
            ("Hide Sidebar", #selector(hideSidebar(_:)), .hidden),
            ("Thumbnails", #selector(showThumbnails(_:)), .thumbnails),
            ("Table of Contents", #selector(showContents(_:)), .tableOfContents),
            ("Highlights and Notes", #selector(showHighlightsAndNotes(_:)), .highlightsAndNotes),
            ("Bookmarks", #selector(showBookmarks(_:)), .bookmarks),
            ("Marks", #selector(showMarks(_:)), .marks),
        ]
        for entry in entries {
            let item = NSMenuItem(title: entry.0, action: entry.1, keyEquivalent: "")
            item.target = self
            item.state = session.sidebar == entry.2 ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for mode in ReadingLayout.allCases {
            let item = NSMenuItem(title: mode.title, action: mode.action, keyEquivalent: "")
            item.target = self
            item.state = readingLayout == mode ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    // MARK: View menu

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
    private func appearanceMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = true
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
        menu.addItem(.separator())
        for (title, tag) in [("Tight", 0), ("Comfortable", 1), ("Loose", 2)] {
            let item = NSMenuItem(title: title, action: #selector(chooseLineSpacing(_:)), keyEquivalent: "")
            item.target = self
            item.tag = tag
            item.state = session.package.state.epubLine == tag ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for (title, tag) in [("Narrow Margins", 0), ("Normal Margins", 1), ("Wide Margins", 2)] {
            let item = NSMenuItem(title: title, action: #selector(chooseMargin(_:)), keyEquivalent: "")
            item.target = self
            item.tag = tag
            item.state = session.package.state.epubMargin == tag ? .on : .off
            menu.addItem(item)
        }
        let justify = NSMenuItem(title: "Justify", action: #selector(chooseJustify(_:)), keyEquivalent: "")
        justify.target = self
        justify.state = session.package.state.epubJustify ? .on : .off
        menu.addItem(justify)
        return menu
    }

    /// The live checkmark for an appearance item, or nil for any other item. Fonts and
    /// themes both offer "Original", so only the action tells them apart.
    private func appearanceState(for item: NSMenuItem) -> NSControl.StateValue? {
        let state = session.package.state
        let checked: Bool
        switch item.action {
        case #selector(chooseTheme(_:)): checked = state.epubTheme == item.title.lowercased()
        case #selector(chooseFont(_:)): checked = state.epubFont == item.title
        case #selector(chooseLineSpacing(_:)): checked = state.epubLine == item.tag
        case #selector(chooseMargin(_:)): checked = state.epubMargin == item.tag
        case #selector(chooseJustify(_:)): checked = state.epubJustify
        default: return nil
        }
        return checked && webController != nil ? .on : .off
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items {
            if let state = appearanceState(for: item) { item.state = state }
        }
    }

    /// Restyles the page, saves shortly after, and moves the checkmarks at once.
    private func appearanceDidChange(from sender: NSMenuItem) {
        webController?.applyLiveStyle()
        session.scheduleViewStateSave()
        let toolbarMenu = (window?.toolbar?.items.first { $0.itemIdentifier == .appearance } as? NSMenuToolbarItem)?.menu
        for menu in [sender.menu, toolbarMenu].compactMap({ $0 }) { menuNeedsUpdate(menu) }
    }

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
            text.deleteToBeginningOfLine(sender)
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

    func showSelectionBar(relativeTo rect: NSRect, in host: NSView) {
        selectionBar.show(session: session, relativeTo: rect, of: host)
    }

    func dismissSelectionBar() { selectionBar.dismiss() }

    func presentNote(_ id: String) {
        // Finish the previous note before claiming this one.
        notePopover.closeIfShown()
        if let pdf = pdfController {
            let host = pdf.noteHostView
            showNote(id, relativeTo: pdf.noteRect(for: id), of: host)
        } else if let web = webController {
            // The page owns where a highlight is, so it is asked, then the popover opens beside it.
            let host = web.noteHostView
            web.noteRect(for: id) { [weak self] rect in
                self?.showNote(id, relativeTo: rect, of: host)
            }
        } else if let host = window?.contentView {
            showNote(id, relativeTo: nil, of: host)
        }
    }

    /// Opens the note editor at `rect`. Without one, the passage is not on this page, so the popover
    /// opens at the middle of the view.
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
    private func stopSlideshow() {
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

    @objc func openInOtherPane(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        var types: [UTType] = [.pdf]
        if let epub = UTType(filenameExtension: "epub") { types.append(epub) }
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
        ReaderDocument.openingIntoPane = true
        NSDocumentController.shared.openDocument(withContentsOf: url, display: false) { [weak self] document, _, _ in
            ReaderDocument.openingIntoPane = false
            guard let self, let reader = document as? ReaderDocument, let book = reader.session else { return }
            self.place(session: book, document: reader, position: position)
        }
    }

    @objc func splitSideBySide(_ sender: Any?) { splitPane(sideBySide: true) }
    @objc func splitStacked(_ sender: Any?) { splitPane(sideBySide: false) }
    @objc func focusNextPane(_ sender: Any?) { focusRelativePane(backward: false) }
    @objc func focusPreviousPane(_ sender: Any?) { focusRelativePane(backward: true) }

    @objc func closePaneOrWindow(_ sender: Any?) {
        guard readingPanes.count > 1 else {
            window?.performClose(sender)
            return
        }
        let index = paneHost.activeIndex
        let closing = readingPanes[index]
        guard paneHost.closeActive() else { return }
        readingPanes.remove(at: index)
        releaseIfUnused(closing)
        retire(closing)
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
        let position = ReadingPosition(page: item.page, cfi: item.cfi, section: item.section, quote: item.quote)
        guard let document else { return }
        place(session: book, document: document, position: position)
    }

    private func splitPane(sideBySide: Bool) {
        guard readingPanes.indices.contains(paneHost.activeIndex) else { return }
        let current = readingPanes[paneHost.activeIndex]
        let wide = (window?.frame.width ?? 1000) >= 900
        let pane = Self.makePane(session: current.session, document: current.document, publishes: false)
        readingPanes.append(pane)
        paneHost.addPane(pane.viewController, sideBySide: sideBySide && wide)
        if let pdf = pane.pdf, let active = current.pdf {
            let position = active.currentPosition()
            DispatchQueue.main.async {
                pdf.reveal(position)
                pdf.freezeLayout()
            }
        }
        for other in readingPanes where other.viewController !== current.viewController && other.viewController !== pane.viewController {
            other.pdf?.freezeLayout()
            other.pdf?.publishesPosition = false
            other.web?.publishesPosition = false
        }
    }

    private func focusRelativePane(backward: Bool) {
        paneHost.focusNext(backward: backward)
        activateCurrentPane()
    }

    private func focusPane(at windowPoint: NSPoint) {
        guard let index = paneHost.index(at: windowPoint), index != paneHost.activeIndex else { return }
        paneHost.focus(at: index)
        activateCurrentPane()
    }

    private func activateCurrentPane() {
        guard readingPanes.indices.contains(paneHost.activeIndex) else { return }
        for (index, pane) in readingPanes.enumerated() {
            let active = index == paneHost.activeIndex
            if !active { pane.pdf?.freezeLayout() }
            pane.pdf?.publishesPosition = active
            pane.web?.publishesPosition = active
            pane.pdf?.ownsFindSession = false
            pane.web?.ownsFindSession = false
        }
        adoptActiveDocument()
        pointReadAloudAtActivePane()
        for (index, pane) in readingPanes.enumerated() {
            let active = index == paneHost.activeIndex
            pane.pdf?.setPaneActive(active)
            pane.web?.setPaneActive(active)
        }
        applyChrome()
        pdfController?.publishCurrentPosition()
        webController?.publishCurrentPosition()
    }

    private func place(session book: ReaderSession, document: ReaderDocument, position: ReadingPosition?) {
        bind(book)
        if let index = readingPanes.firstIndex(where: { $0.session === book && $0.viewController !== readingPanes[paneHost.activeIndex].viewController }) {
            show(position, in: readingPanes[index])
            return
        }
        if readingPanes.count > 1, let index = readingPanes.indices.first(where: { $0 != paneHost.activeIndex }) {
            let old = readingPanes[index]
            if old.session !== book {
                let pane = Self.makePane(session: book, document: document, publishes: false)
                readingPanes[index] = pane
                paneHost.replace(at: index, with: pane.viewController)
                releaseIfUnused(old)
                retire(old)
            }
            show(position, in: readingPanes[index])
            return
        }
        let pane = Self.makePane(session: book, document: document, publishes: false)
        readingPanes.append(pane)
        let wide = (window?.frame.width ?? 1000) >= 900
        paneHost.addPane(pane.viewController, sideBySide: wide)
        show(position, in: pane)
    }

    private func show(_ position: ReadingPosition?, in pane: ReadingPane) {
        let fallback = ReadingPosition(page: pane.session.page, zoom: pane.session.zoom)
        let target = position ?? fallback
        DispatchQueue.main.async {
            if let pdf = pane.pdf { pdf.showInPane(target) }
            if let web = pane.web { web.showInPane(target) }
        }
    }

    private func releaseIfUnused(_ pane: ReadingPane) {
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
        pane.web?.tearDown()
    }

    private func adoptActiveDocument() {
        guard let doc = readingPanes[paneHost.activeIndex].document else { return }
        adopt(doc)
    }

    private func adopt(_ document: ReaderDocument) {
        guard self.document !== document else {
            session.undoManager = document.undoManager
            document.refreshSubtitle()
            return
        }
        self.document?.removeWindowController(self)
        document.addWindowController(self)
        window?.isDocumentEdited = document.isDocumentEdited
        session.undoManager = document.undoManager
        document.refreshSubtitle()
    }

    private func otherWindowShows(_ session: ReaderSession) -> Bool {
        for case let reader as ReaderDocument in NSDocumentController.shared.documents {
            for controller in reader.windowControllers {
                guard let window = controller as? ReaderWindowController, window !== self else { continue }
                if window.shows(session) { return true }
            }
        }
        return false
    }

    private func bind(_ session: ReaderSession) {
        guard boundSessions.insert(ObjectIdentifier(session)).inserted else { return }
        let previousPage = session.onPageChange
        session.onPageChange = { [weak self] in
            previousPage?()
            guard let self, self.session === session else { return }
            self.pdfController?.consumePendingJump()
            self.webController?.consumePendingJump()
        }
        let previousToast = session.onToast
        session.onToast = { [weak self] text in
            guard let self, self.session === session else {
                previousToast?(text)
                return
            }
            self.presentToast(text)
        }
        let previousNote = session.onPresentNote
        session.onPresentNote = { [weak self] id in
            guard let self, self.session === session else {
                previousNote?(id)
                return
            }
            self.presentNote(id)
        }
        let previousLookup = session.onPresentLookup
        session.onPresentLookup = { [weak self] in
            guard let self, self.session === session else {
                previousLookup?()
                return
            }
            self.presentLookup()
        }
        let previousReveal = session.onRevealInObsidian
        session.onRevealInObsidian = { [weak self] id in
            guard let self, self.session === session else {
                previousReveal?(id)
                return
            }
            self.revealObsidian(id: id)
        }
        let previousDismiss = session.onDismissNoteEditors
        session.onDismissNoteEditors = { [weak self] tokens in
            previousDismiss?(tokens)
            self?.notePopover.dismiss(ifEditing: tokens)
        }
        let previousRead = session.onReadFromSelection
        session.onReadFromSelection = { [weak self] in
            guard let self, self.session === session else {
                previousRead?()
                return
            }
            self.startReading(from: session.selection)
        }
        let previousCapture = session.onCaptureSelection
        session.onCaptureSelection = { [weak self] done in
            guard let self, self.session === session else {
                if let previousCapture { previousCapture(done) } else { done() }
                return
            }
            if let web = self.webController {
                web.captureSelection(completion: done)
            } else {
                self.pdfController?.captureSelection()
                done()
            }
        }
    }

    private static func makePane(session: ReaderSession, document: ReaderDocument?, publishes: Bool) -> ReadingPane {
        if session.isPDF {
            let pdf = PDFContainerViewController(session: session)
            pdf.publishesPosition = publishes
            pdf.ownsFindSession = false
            return ReadingPane(document: document, session: session, pdf: pdf, web: nil)
        }
        let web = WebDocumentContainerViewController(session: session)
        web.publishesPosition = publishes
        web.ownsFindSession = false
        return ReadingPane(document: document, session: session, pdf: nil, web: web)
    }

    private func handlePaneChord(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 48, flags.contains(.control), !flags.contains(.command) {
            focusRelativePane(backward: flags.contains(.shift))
            paneChord = false
            return true
        }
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

    @objc func highlight1(_ sender: Any?) { highlight(1) }
    @objc func highlight2(_ sender: Any?) { highlight(2) }
    @objc func highlight3(_ sender: Any?) { highlight(3) }
    @objc func highlight4(_ sender: Any?) { highlight(4) }
    @objc func highlight5(_ sender: Any?) { highlight(5) }
    @objc func highlight6(_ sender: Any?) { highlight(6) }
    @objc func highlightLast(_ sender: Any?) { session.highlightLast(); pdfController?.refreshAnnotations(); applyChrome() }
    private func highlight(_ color: Int) {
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
    @objc func revealInObsidian(_ sender: Any?) {
        revealObsidian(id: nil)
    }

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
                // Vault saving is paused and this chapter file does not exist yet:
                // fall back to an existing notes file or book README so Obsidian still routes to a real page.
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

    private func vaultMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "Reveal Chapter", action: #selector(revealInObsidian(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Reveal Vocabulary", action: #selector(revealVocabulary(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Open Vault Folder", action: #selector(openVaultFolder(_:)), keyEquivalent: "")
        menu.addItem(withTitle: session.vaultEnabled ? "Pause Saving" : "Resume Saving", action: #selector(pauseVault(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Vault Settings…", action: #selector(showVaultSettings(_:)), keyEquivalent: "")
        for item in menu.items {
            item.target = self
        }
        return menu
    }

    private func offerVaultSave() {
        guard session.usesVault, session.vaultLoose, !session.vaultEnabled else { return }
        let key = "reader.vaultOffer." + session.bookURL.path
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        // Never run a modal event loop from windowDidBecomeKey. That can leave
        // NSDocument's open activity unfinished; a later ⌘S then waits forever
        // on the serialization semaphore.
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

    private func showTipStrip() {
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

private enum ReadingLayout: CaseIterable {
    case continuous, single, twoPages, contact

    var title: String {
        switch self {
        case .continuous: return "Continuous Scroll"
        case .single: return "Single Page"
        case .twoPages: return "Two Pages"
        case .contact: return "Contact Sheet"
        }
    }

    var action: Selector {
        switch self {
        case .continuous: return #selector(ReaderWindowController.toggleContinuous(_:))
        case .single: return #selector(ReaderWindowController.singlePage(_:))
        case .twoPages: return #selector(ReaderWindowController.twoPages(_:))
        case .contact: return #selector(ReaderWindowController.showContactSheet(_:))
        }
    }
}

private extension ReaderWindowController {
    var readingLayout: ReadingLayout {
        if session.sidebar == .contactSheet { return .contact }
        if session.twoPages { return .twoPages }
        if session.continuous { return .continuous }
        return .single
    }
}

private final class PassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private extension NSToolbarItem.Identifier {
    static let sidebarModes = NSToolbarItem.Identifier("sidebarModes")
    static let backForward = NSToolbarItem.Identifier("backForward")
    static let search = NSToolbarItem.Identifier("search")
    static let findCount = NSToolbarItem.Identifier("findCount")
    static let highlight = NSToolbarItem.Identifier("highlight")
    static let addNote = NSToolbarItem.Identifier("addNote")
    static let zoomIn = NSToolbarItem.Identifier("zoomIn")
    static let zoomOut = NSToolbarItem.Identifier("zoomOut")
    static let appearance = NSToolbarItem.Identifier("appearance")
    static let inspector = NSToolbarItem.Identifier("inspector")
    static let syncStatus = NSToolbarItem.Identifier("syncStatus")
    static let vault = NSToolbarItem.Identifier("vault")
    static let listen = NSToolbarItem.Identifier("listen")
}
