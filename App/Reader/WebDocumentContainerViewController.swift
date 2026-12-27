import AppKit
import PDFKit
import ReaderCore
import SwiftUI
import WebKit

/// EPUB, Markdown and HTML share this WKWebView. Reflow zoom changes the font size. Two-page mode uses CSS
/// columns, which is an approximation.
final class WebDocumentContainerViewController: NSViewController {
    let session: ReaderSession
    var publishesPosition = true
    var ownsFindSession = false
    var webView: ReaderWebView?
    private let titleStrip = PaneTitleStrip()
    private var findBar: NSSearchField { titleStrip.findField }
    private var stripTop: NSLayoutConstraint?
    var fontScale: Double = 1
    var isPinching = false
    var lastPinchToastPercent: Int?
    private var contactHost: NSHostingController<WebContactSheet>?
    var spineLoaded = false
    var didEmitFirstDrawn = false
    var displayedSpineIndex = 0
    var loadedLayout: PageLayout?
    private(set) var watcher: MarkdownFileWatcher?
    private var keyMonitor: Any?
    var acceptSpineReports = false
    var didRestoreOpeningPosition = false
    var chapterIndex = 0
    var chapterScroll: Double = 0
    var pendingChapterScroll: Double?
    /// A target reveal queued before `didFinish` completes (for example, opening an annotation in a split pane).
    var pendingReveal: ReadingPosition?
    /// A `#fragment` to scroll to once the spine item it links into has loaded.
    var pendingFragment: (index: Int, id: String)?
    private var lastFindQuery = ""
    private var findCommitted = false
    private var didFindQuery = false
    var hasLoadedDocument = false
    private var initialLoadScheduled = false
    let healthMonitor = WebViewHealthMonitor()
    private var webViewConstraints: [NSLayoutConstraint] = []
    var onManualScrollDuringTTS: (() -> Void)?
    /// The open document changed under the player, so its plan no longer matches the page.
    var onTTSContentInvalidated: (() -> Void)?
    var ttsBottomInset: CGFloat = 0 {
        didSet {
            noteEditor?.updateViewport(bottomInset: ttsBottomInset)
            (view.window?.windowController as? ReaderWindowController)?.helpCard.viewportChanged()
        }
    }
    var ttsActiveHighlight: TTSWebHighlight?
    /// The spine item a single-page EPUB is loading so the voice can continue there.
    /// Set while a page loads because the voice moved to a section the old page lacked.
    var ttsPendingScroll: TTSPendingScroll?
    /// The spine items in the current single or two-page document.
    var loadedSpineIndices: Set<Int> = []
    var ttsViewport: (section: Int, offset: Int)?
    weak var noteEditor: NotePopoverController?
    /// Set while a help card follows a passage in this pane.
    var onHelpMove: ((HelpPlace?) -> Void)?
    lazy var cachedSpinePlacements: [SpinePlacement] = {
        guard let epub = session.epub else { return [] }
        return SpineChapters.placements(spine: epub.spine, toc: epub.toc)
    }()

    init(session: ReaderSession) {
        self.session = session
        super.init(nibName: nil, bundle: nil)
        wireHealthMonitor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    deinit {
        session.unwatchAnnotations(self)
        healthMonitor.tearDown()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    private func wireHealthMonitor() {
        healthMonitor.hasWindow = { [weak self] in self?.view.window != nil }
        healthMonitor.isContainerVisible = { [weak self] in self?.isContainerVisibleOnScreen ?? false }
        healthMonitor.isViewVisible = { [weak self] in self?.isViewVisibleOnScreen ?? false }
        healthMonitor.isSpineLoaded = { [weak self] in self?.spineLoaded ?? false }
        healthMonitor.hasLoadedDocument = { [weak self] in self?.hasLoadedDocument ?? false }
        healthMonitor.expectsContent = { [weak self] in
            guard let self else { return false }
            return self.session.isArticle || !(self.session.epub?.spine.isEmpty ?? true)
        }
        healthMonitor.currentWebView = { [weak self] in self?.webView }
        healthMonitor.onRebuildWebView = { [weak self] in self?.installWebView() }
        healthMonitor.onReloadDocument = { [weak self] in self?.loadDocument() }
    }

    /// Releases the file watcher, observers, key monitor, and web view when the pane
    /// is closed or replaced, or its window closes.
    func tearDown() {
        session.unwatchAnnotations(self)
        onHelpMove = nil
        contactHost?.view.removeFromSuperview()
        contactHost = nil
        watcher?.stop()
        watcher = nil
        healthMonitor.tearDown()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        detachWebView()
    }

    var documentDirectory: String { session.bookURL.deletingLastPathComponent().path }

    var appearance: WebAppearance { WebAppearance(state: session.package.state) }

    private var isContainerVisibleOnScreen: Bool {
        guard let window = view.window, window.isVisible,
              window.occlusionState.contains(.visible),
              contactHost == nil,
              view.bounds.width >= 80, view.bounds.height >= 80 else { return false }
        return true
    }

    var isViewVisibleOnScreen: Bool {
        guard isContainerVisibleOnScreen,
              let webView, !webView.isHidden,
              webView.bounds.width >= 80, webView.bounds.height >= 80 else { return false }
        return true
    }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        findBar.target = self
        findBar.action = #selector(submitFind)
        (findBar.cell as? NSActionCell)?.sendsActionOnEndEditing = false
        titleStrip.onPrevious = { [weak self] in self?.find(forward: false) }
        titleStrip.onNext = { [weak self] in self?.find(forward: true) }
        titleStrip.onClose = { [weak self] in self?.dismissFind() }
        view.addSubview(titleStrip)
        let stripConstraint = titleStrip.topAnchor.constraint(equalTo: view.topAnchor)
        stripTop = stripConstraint
        NSLayoutConstraint.activate([
            titleStrip.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            titleStrip.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stripConstraint,
        ])
        let ring = PaneFocusRing()
        ring.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(ring)
        NSLayoutConstraint.activate([
            ring.topAnchor.constraint(equalTo: titleStrip.topAnchor),
            ring.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            ring.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ring.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        fontScale = WebZoom.clamp(session.zoom)
        let opening = publishesPosition ? session.openingPosition : nil
        chapterIndex = max((opening?.page ?? session.page) - 1, 0)
        chapterScroll = opening?.scrollY ?? session.package.state.scrollY ?? 0
        displayedSpineIndex = chapterIndex
        installWebView()
        session.watchAnnotations(self) { [weak self] in
            guard let self else { return }
            self.webView?.evaluateJavaScript("""
            if (window.readerPaint) {
              window.readerPaint(\(self.highlightScript()));
              window.readerMarginNotes(\(self.marginNoteScript()), \(self.session.showMarginNotes ? "true" : "false"));
              window.readerEchoes(\(self.echoScript()));
            }
            """) { [weak self] _, _ in
                guard let self else { return }
                ReaderSignals.emit(
                    ReaderSignals.annotationsPainted,
                    object: self,
                    document: self.session.bookURL.path,
                    info: [
                        "kind": self.session.bookKind.rawValue,
                        "highlights": "\(self.session.highlights.count)",
                        "notes": "\(self.session.notes.count)",
                    ]
                )
            }
        }
        setPaneActive(publishesPosition)
        if session.isMarkdown {
            watcher = MarkdownFileWatcher(url: session.bookURL, initial: session.bookData) { [weak self] data in
                self?.reloadMarkdown(data)
            }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window == self.view.window, self.view.window?.firstResponder is WKWebView else { return event }
            let shift = event.modifierFlags.contains(.shift)
            if event.keyCode == 49 {
                // The window's monitor turns Space into play/pause while the player is open.
                if (self.view.window?.windowController as? ReaderWindowController)?.isTTSPresented == true { return event }
                self.scrollPage(forward: !shift)
                return nil
            }
            if event.keyCode == 124 { self.scrollPage(forward: true); return nil }
            if event.keyCode == 123 { self.scrollPage(forward: false); return nil }
            return event
        }
    }

    /// Defers the first WebKit load until the window is attached and laid out so WebContent
    /// does not spawn while the view is zero-sized and occluded (which can leave macOS
    /// WebKit stuck with a hidden remote layer tree).
    override func viewDidAppear() {
        super.viewDidAppear()
        healthMonitor.observeOcclusion(of: view.window)
        applyLiveStyle()
        if !hasLoadedDocument {
            guard !initialLoadScheduled else { return }
            initialLoadScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.initialLoadScheduled = false
                guard !self.hasLoadedDocument, self.webView != nil, self.view.window != nil else { return }
                self.hasLoadedDocument = true
                self.loadDocument()
            }
        } else {
            healthMonitor.ensureHealthAfterReveal(delay: 0.35)
        }
    }

    override func viewWillDisappear() {
        capturePositionForSave()
        super.viewWillDisappear()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        healthMonitor.handleVisibilityHidden()
    }

    func closeHelp() {
        guard onHelpMove != nil else { return }
        (view.window?.windowController as? ReaderWindowController)?.helpCard.tearDown()
    }

    private func detachWebView() {
        noteEditor?.closeIfShown()
        closeHelp()
        healthMonitor.didDetachWebView()
        spineLoaded = false
        NSLayoutConstraint.deactivate(webViewConstraints)
        webViewConstraints = []
        if let webView {
            webView.onReadAloudFromHere = nil
            webView.onMagnify = nil
            webView.onSmartMagnify = nil
            webView.session = nil
            webView.stopLoading()
            webView.navigationDelegate = nil
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "reader")
            webView.removeFromSuperview()
        }
        webView = nil
    }

    private func installWebView() {
        detachWebView()
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(WeakScriptMessageHandler(self), name: "reader")
        let isHTML = session.bookKind == .html
        if isHTML { configuration.defaultWebpagePreferences.allowsContentJavaScript = false }
        let roots = [documentDirectory] + (isHTML ? [] : session.vaultRoot.map { [$0] } ?? []) + (session.epubRoot.map { [$0.path] } ?? [])
        configuration.setURLSchemeHandler(LocalAssetSchemeHandler { roots }, forURLScheme: LocalAssetSchemeHandler.scheme)
        configuration.setURLSchemeHandler(BundledAssetSchemeHandler(), forURLScheme: BundledAssetSchemeHandler.scheme)
        let initialFrame = view.bounds.width > 0 && view.bounds.height > 0 ? view.bounds : NSRect(x: 0, y: 0, width: 800, height: 600)
        let webView = ReaderWebView(frame: initialFrame, configuration: configuration)
        webView.navigationDelegate = self
        webView.onReadAloudFromHere = { [weak self] point in self?.readAloudFromContextMenu(at: point) }
        webView.onMagnify = { [weak self] event in self?.handleMagnify(event) }
        webView.onSmartMagnify = { [weak self] in self?.handleSmartMagnify() }
        webView.session = session
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.setAccessibilityIdentifier(AccessibilityID.readerSurface)
        webView.setAccessibilityLabel("Document content")
        webView.underPageBackgroundColor = pageBackgroundColor()
        webView.isHidden = contactHost != nil
        self.webView = webView
        if let bottomSubview = view.subviews.first {
            view.addSubview(webView, positioned: .below, relativeTo: bottomSubview)
        } else {
            view.addSubview(webView)
        }
        let constraints = [
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            webView.topAnchor.constraint(equalTo: titleStrip.bottomAnchor),
        ]
        webViewConstraints = constraints
        NSLayoutConstraint.activate(constraints)
    }

    private func scrollPage(forward: Bool) {
        userNavigatedDuringTTS()
        let direction = forward ? 1 : -1
        let check = forward ? "window.scrollY + window.innerHeight >= document.body.scrollHeight - 8" : "window.scrollY <= 8"
        webView?.evaluateJavaScript("window.scrollBy(0, window.innerHeight * 0.9 * \(direction)); \(check)") { [weak self] result, _ in
            guard let self else { return }
            if (result as? Bool) == true, self.session.isEPUB {
                if forward { self.nextPage() } else if self.session.page > 1 { self.previousPage() }
            }
        }
    }

    /// Which spine items the page holds. Markdown always holds the whole file.
    enum PageLayout { case wholeDocument, single, twoPages }

    var pageLayout: PageLayout {
        if session.isArticle || session.continuous { return .wholeDocument }
        return session.twoPages ? .twoPages : .single
    }

    /// Reloads only when the layout needs different content in the page.
    func applyDisplayMode() {
        guardTTSProgrammaticScroll()
        if hasLoadedDocument, loadedLayout != pageLayout {
            healthMonitor.resetRecoveryAttempts()
            aimTTSReloadAtVoice()
            if ttsPendingScroll == nil, pendingChapterScroll == nil {
                pendingChapterScroll = chapterScroll
            }
            loadDocument()
        }
        applyLiveStyle()
        if spineLoaded { followTTSAfterRestyle() }
    }

    func setContactSheet(_ visible: Bool) {
        if visible {
            noteEditor?.closeIfShown()
            closeHelp()
        }
        contactHost?.view.removeFromSuperview()
        contactHost = nil
        webView?.isHidden = visible
        guard visible else {
            healthMonitor.ensureHealthAfterReveal(delay: 0.35)
            return
        }
        healthMonitor.handleVisibilityHidden()
        let host = NSHostingController(rootView: WebContactSheet(session: session) { [weak self] index in
            self?.session.setSidebar(.thumbnails)
            self?.userNavigatedDuringTTS()
            self?.showSection(index: index)
            (self?.view.window?.windowController as? ReaderWindowController)?.applyChrome()
        })
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        contactHost = host
    }

    /// Restyles the page in place. A page still loading is styled by `didFinish`.
    func applyLiveStyle() {
        if spineLoaded { webView?.evaluateJavaScript(liveStyleScript()) }
        webView?.underPageBackgroundColor = pageBackgroundColor()
        noteEditor?.applyPalette()
        let windowStyle = windowAppearance()
        if let window = view.window, window.appearance?.name != windowStyle?.name {
            window.appearance = windowStyle
        }
    }

    private func liveStyleScript() -> String {
        let style = appearance
        if session.isArticle {
            var values = style.markdownVariables(fontScale: fontScale)
            if style.fontCSS.isEmpty { values["--font-family"] = "\"Iowan Old Style\", Georgia, serif" }
            let variables = (try? JSONEncoder().encode(values))
                .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            return "window.readerStyle && window.readerStyle(\(WebHTMLBuilder.javaScriptString(style.theme)), \(variables), \(session.twoPages), \(WebHTMLBuilder.javaScriptString(style.highlightCSS)));"
        }
        let family = style.fontCSS.isEmpty ? "inherit" : style.fontCSS
        return """
        document.body.style.fontSize = '\(16 * fontScale)px';
        document.body.style.fontFamily = '\(family)';
        document.body.style.lineHeight = '\(style.lineHeight)';
        document.body.style.margin = '\(style.marginPx)px auto';
        document.body.style.background = '\(style.background)';
        document.body.style.color = '\(style.foreground)';
        document.body.style.textAlign = '\(style.align)';
        window.readerTTSSetTheme && window.readerTTSSetTheme(\(WebHTMLBuilder.javaScriptString(style.theme)));
        window.readerLayoutMarginNotes && window.readerLayoutMarginNotes();
        """
    }

    private func pageBackgroundColor() -> NSColor {
        guard let hex = appearance.backgroundHex else { return session.isArticle ? ReaderCardPalette.paper : .textBackgroundColor }
        return NSColor(
            srgbRed: CGFloat(hex >> 16 & 0xFF) / 255,
            green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }

    private func windowAppearance() -> NSAppearance? {
        switch session.package.state.epubTheme {
        case "night": return NSAppearance(named: .darkAqua)
        case "paper", "quiet": return NSAppearance(named: .aqua)
        default: return nil
        }
    }

    func nextPage() {
        session.finishViewRestoreNow()
        userNavigatedDuringTTS()
        let target = min(session.page, max(session.pageCount - 1, 0))
        showSection(index: target)
    }

    func previousPage() {
        session.finishViewRestoreNow()
        userNavigatedDuringTTS()
        let target = max(session.page - 2, 0)
        showSection(index: target)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        noteEditor?.updateViewport(bottomInset: ttsBottomInset)
        guard let window = view.window, let constraint = stripTop else { return }
        let topInWindow = view.convert(view.bounds, to: nil).maxY
        let overlap = topInWindow - window.contentLayoutRect.maxY
        let constant = overlap > 0.5 ? overlap : 0
        if abs(constraint.constant - constant) > 0.5 {
            constraint.constant = constant
        }
        refreshPaneTitle()
    }

    func setPaneActive(_ active: Bool) {
        titleStrip.setActive(active)
        refreshPaneTitle()
    }

    var isFindVisible: Bool { titleStrip.isFindVisible }

    func focusFind() {
        setPaneActive(true)
        titleStrip.setFindVisible(true)
        if findBar.stringValue.isEmpty { findBar.stringValue = session.findQuery }
        view.layoutSubtreeIfNeeded()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.view.window?.makeFirstResponder(self.findBar)
            self.findBar.currentEditor()?.selectAll(nil)
        }
    }

    func dismissFind() {
        titleStrip.setFindVisible(false)
        titleStrip.setCount("")
        if session.sidebar == .searchResults {
            session.sidebar = session.sidebarBeforeSearch ?? .thumbnails
            session.sidebarBeforeSearch = nil
            session.searchHits = []
            (view.window?.windowController as? ReaderWindowController)?.applyChrome()
        }
        if let webView { view.window?.makeFirstResponder(webView) }
    }

    func toggleFind() {
        focusFind()
    }

    func setFindCount(_ text: String) {
        titleStrip.setCount(text)
    }

    func refreshPaneTitle() {
        let title = session.bookURL.deletingPathExtension().lastPathComponent
        titleStrip.show(title: title, page: "p. \(displayedSpineIndex + 1)")
    }

    func search(_ query: String, explicitAdvance: Bool = true) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let hasMatches = didFindQuery && trimmed == lastFindQuery
        let command = FindQuery.command(query: trimmed, previous: lastFindQuery, hasMatches: hasMatches, committed: findCommitted, explicitAdvance: explicitAdvance)
        findBar.stringValue = trimmed
        session.findQuery = trimmed
        switch command {
        case .begin:
            lastFindQuery = trimmed
            findCommitted = false
            didFindQuery = true
            runFind(forward: true, fresh: true)
        case .stay:
            findCommitted = true
        case .step:
            runFind(forward: true, fresh: false)
        }
    }

    @objc private func submitFind() {
        search(findBar.stringValue.isEmpty ? session.findQuery : findBar.stringValue, explicitAdvance: FindCommit.isExplicitAdvance())
    }

    func find(forward: Bool) {
        runFind(forward: forward, fresh: false)
    }

    /// `fresh` selects the first match at or after the caret. Find Next passes false so the current hit is not chosen again.
    private func runFind(forward: Bool, fresh: Bool) {
        let query = findBar.stringValue.isEmpty ? session.findQuery : findBar.stringValue
        session.findQuery = query
        ownsFindSession = true
        (view.window?.windowController as? ReaderWindowController)?.claimFindSession(from: self)
        guard !query.isEmpty else { return }
        let escaped = query
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        webView?.evaluateJavaScript("window.readerFind && window.readerFind('\(escaped)', \(forward), \(fresh))", completionHandler: nil)
    }

    func hasActiveSelection(completion: @escaping (Bool) -> Void) {
        guard let webView else { return completion(false) }
        webView.evaluateJavaScript("String(document.getSelection()).trim().length > 0") { result, _ in
            completion(result as? Bool ?? false)
        }
    }

    /// Reads the DOM selection and only then runs `completion`, on the main queue.
    func captureSelection(completion: @escaping () -> Void) {
        guard let webView else {
            completion()
            return
        }
        webView.evaluateJavaScript("window.readerSelection && window.readerSelection()") { [weak self] result, error in
            DispatchQueue.main.async {
                if let self, let object = result as? [String: Any],
                   let payload = WebBridgeMessage.parseSelection(object), !payload.text.isEmpty {
                    if let index = payload.index { self.applySection(index) }
                    self.session.selection = self.selectionContext(from: payload)
                } else if error == nil {
                    self?.session.selection = nil
                }
                completion()
            }
        }
    }

    func selectionContext(from payload: WebSelectionPayload) -> SelectionContext {
        SelectionContext(
            text: payload.text,
            cfi: payload.cfi,
            section: session.sectionTitle,
            prefix: payload.prefix,
            suffix: payload.suffix,
            sentence: payload.sentence,
            rects: [],
            ttsStart: payload.ttsStart
        )
    }

    func viewRect(from cssRect: WebCSSRect, in webView: WKWebView) -> NSRect {
        let x = CGFloat(cssRect.x)
        let y = CGFloat(cssRect.y)
        let width = CGFloat(cssRect.width)
        let height = CGFloat(cssRect.height)
        if webView.isFlipped {
            return NSRect(x: x, y: y, width: width, height: height)
        }
        return NSRect(x: x, y: webView.bounds.height - y - height, width: width, height: height)
    }

    var noteHostView: NSView { webView ?? view }

    func reserveNoteSpace(_ height: CGFloat, for id: String) {
        guard session.isArticle, spineLoaded, height.isFinite,
              noteEditor?.activeID(in: noteHostView) == id else { return }
        webView?.callAsyncJavaScript("window.readerNoteSpace?.(id, height);",
            arguments: ["id": id, "height": Double(height)], in: nil, in: .page, completionHandler: nil)
    }

    func trackNote(_ id: String?) {
        guard spineLoaded else { return }
        let key = id.map(WebHTMLBuilder.javaScriptString) ?? "null"
        webView?.evaluateJavaScript("window.readerTrackNote?.(\(key));", completionHandler: nil)
    }

    /// Where the highlight for `id` is, in the web view's own coordinates. Scrolls it into view when
    /// it is off screen. Nil when the page does not show it.
    func noteRect(for id: String, completion: @escaping (NSRect?, Double?) -> Void) {
        guard let webView, spineLoaded else { return completion(nil, nil) }
        let key = session.annotation(matching: id)?.id ?? id
        webView.callAsyncJavaScript(
            "return window.readerNoteAnchor?.(id);",
            arguments: ["id": key], in: nil, in: .page
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, let webView = self.webView,
                      case .success(let value) = result, let body = value as? [String: Any],
                      case .noteAnchor(_, let rect?, let marginX) = WebBridgeMessage.parse(body) else { return completion(nil, nil) }
                completion(self.viewRect(from: rect, in: webView), marginX)
            }
        }
    }

    /// A JSON array literal; JSONSerialization escapes newlines and `</script>` slashes.
    func json(_ value: [[String: Any]]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }
}
