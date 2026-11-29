import AppKit
import PDFKit
import ReaderCore
import SwiftUI
import QuartzCore
import WebKit

/// `WKUserContentController` retains its handlers, and the web view the controller owns
/// retains that. This proxy breaks the cycle back to the view controller.
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

/// EPUB and Markdown share this WKWebView. The core package parses both on any platform;
/// WebKit only displays them. Reflow zoom changes the font size. Two-page mode uses CSS
/// columns, which is an approximation.
final class WebDocumentContainerViewController: NSViewController, WKScriptMessageHandler, WKNavigationDelegate {
    let session: ReaderSession
    var publishesPosition = true
    var ownsFindSession = false
    var webView: ReaderWebView?
    private let titleStrip = PaneTitleStrip()
    private var findBar: NSSearchField { titleStrip.findField }
    private var stripTop: NSLayoutConstraint?
    private var fontScale: Double = 1
    private var contactHost: NSHostingController<WebContactSheet>?
    var spineLoaded = false
    private var displayedSpineIndex = 0
    private var loadedLayout: PageLayout?
    private var watcher: MarkdownFileWatcher?
    private var keyMonitor: Any?
    private var acceptSpineReports = false
    private var chapterIndex = 0
    private var chapterScroll: Double = 0
    private var pendingChapterScroll: Double?
    private var pendingFlash: String?
    private var lastFindQuery = ""
    private var findCommitted = false
    private var didFindQuery = false
    private var hasLoadedDocument = false
    private var initialLoadScheduled = false
    private var loadGeneration = 0
    private var probeGeneration = 0
    private var loadTimeoutGeneration = 0
    private var recoveryAttempts = 0
    private var pendingHiddenRecoveryReason: String?
    private var renderHealthWorkItem: DispatchWorkItem?
    private var frameWatchdogWorkItem: DispatchWorkItem?
    private var loadTimeoutWorkItem: DispatchWorkItem?
    private var occlusionObserver: NSObjectProtocol?
    private var webViewConstraints: [NSLayoutConstraint] = []
    var onManualScrollDuringTTS: (() -> Void)?
    /// The open document changed under the player, so its plan no longer matches the page.
    var onTTSContentInvalidated: (() -> Void)?
    var ttsBottomInset: CGFloat = 0
    var ttsActiveHighlight: TTSWebHighlight?
    /// The spine item a single-page EPUB is loading so the voice can continue there.
    var ttsPendingSection: Int?
    var ttsViewport: (section: Int, offset: Int)?
    private var lastSelectionRect: NSRect?
    private var lookupPopover: NSPopover?

    init(session: ReaderSession) {
        self.session = session
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    deinit {
        session.unwatchAnnotations(self)
        renderHealthWorkItem?.cancel()
        frameWatchdogWorkItem?.cancel()
        loadTimeoutWorkItem?.cancel()
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    /// Releases the file watcher, observers, key monitor, and web view when the pane
    /// is closed or replaced, or its window closes.
    func tearDown() {
        session.unwatchAnnotations(self)
        lookupPopover?.close()
        lookupPopover = nil
        contactHost?.view.removeFromSuperview()
        contactHost = nil
        watcher?.stop()
        watcher = nil
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        detachWebView()
    }

    private var documentDirectory: String { session.bookURL.deletingLastPathComponent().path }

    private var isContainerVisibleOnScreen: Bool {
        guard let window = view.window, window.isVisible,
              window.occlusionState.contains(.visible),
              contactHost == nil,
              view.bounds.width >= 80, view.bounds.height >= 80 else { return false }
        return true
    }

    private var isViewVisibleOnScreen: Bool {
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
        fontScale = session.zoom
        chapterIndex = max(session.page - 1, 0)
        installWebView()
        session.watchAnnotations(self) { [weak self] in
            guard let self else { return }
            self.webView?.evaluateJavaScript("window.readerPaint && window.readerPaint(\(self.highlightScript())); window.readerMarginNotes && window.readerMarginNotes(\(self.marginNoteScript()));")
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
        observeWindowOcclusion()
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
            ensureDocumentHealthAfterReveal(delay: 0.35)
        }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        handleVisibilityHidden()
    }

    private func observeWindowOcclusion() {
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
        guard let window = view.window else { return }
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            if self.isContainerVisibleOnScreen {
                self.ensureDocumentHealthAfterReveal(delay: 0.45)
            } else {
                self.handleVisibilityHidden()
            }
        }
    }

    private func invalidateInFlightHealthProbes() {
        probeGeneration += 1
        renderHealthWorkItem?.cancel()
        renderHealthWorkItem = nil
        frameWatchdogWorkItem?.cancel()
        frameWatchdogWorkItem = nil
    }

    private func cancelLoadTimeout() {
        loadTimeoutGeneration += 1
        loadTimeoutWorkItem?.cancel()
        loadTimeoutWorkItem = nil
    }

    private func handleVisibilityHidden() {
        invalidateInFlightHealthProbes()
        cancelLoadTimeout()
    }

    /// Re-checks a loaded page, flushes deferred recovery, or arms a fresh load timeout on reveal.
    private func ensureDocumentHealthAfterReveal(delay: TimeInterval) {
        guard hasLoadedDocument || pendingHiddenRecoveryReason != nil, isContainerVisibleOnScreen else { return }
        invalidateInFlightHealthProbes()
        if let reason = pendingHiddenRecoveryReason {
            pendingHiddenRecoveryReason = nil
            recoverBlankWebView(reason: reason)
            return
        }
        guard isViewVisibleOnScreen else { return }
        if spineLoaded {
            scheduleRenderHealthCheck(delay: delay)
        } else {
            scheduleLoadTimeout(generation: loadGeneration, delay: 6.0, allowProgressGrace: true)
        }
    }

    private func detachWebView() {
        // Invalidates any in-flight probes or recovery callbacks bound to the old WKWebView.
        loadGeneration += 1
        pendingHiddenRecoveryReason = nil
        invalidateInFlightHealthProbes()
        cancelLoadTimeout()
        spineLoaded = false
        NSLayoutConstraint.deactivate(webViewConstraints)
        webViewConstraints = []
        if let webView {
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
        configuration.userContentController.add(WeakScriptMessageHandler(target: self), name: "reader")
        let roots = [documentDirectory] + (session.vaultRoot.map { [$0] } ?? [])
        configuration.setURLSchemeHandler(LocalAssetSchemeHandler { roots }, forURLScheme: LocalAssetSchemeHandler.scheme)
        let initialFrame = view.bounds.width > 0 && view.bounds.height > 0 ? view.bounds : NSRect(x: 0, y: 0, width: 800, height: 600)
        let webView = ReaderWebView(frame: initialFrame, configuration: configuration)
        webView.navigationDelegate = self
        webView.onReadAloudFromHere = { [weak self] point in self?.readAloudFromContextMenu(at: point) }
        webView.session = session
        webView.translatesAutoresizingMaskIntoConstraints = false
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
        let direction = forward ? 1 : -1
        let check = forward ? "window.scrollY + window.innerHeight >= document.body.scrollHeight - 8" : "window.scrollY <= 8"
        webView?.evaluateJavaScript("window.scrollBy(0, window.innerHeight * 0.9 * \(direction)); \(check)") { [weak self] result, _ in
            guard let self, (result as? Bool) == true else { return }
            if self.session.isMarkdown { return }
            if forward { self.nextPage() } else if self.session.page > 1 { self.previousPage() }
        }
    }

    /// Which spine items the page holds. Markdown always holds the whole file.
    private enum PageLayout { case wholeDocument, single, twoPages }

    private var pageLayout: PageLayout {
        if session.isMarkdown || session.continuous { return .wholeDocument }
        return session.twoPages ? .twoPages : .single
    }

    /// Reloads only when the layout needs different content in the page.
    func applyDisplayMode() {
        if hasLoadedDocument, loadedLayout != pageLayout {
            recoveryAttempts = 0
            loadDocument()
        }
        applyLiveStyle()
    }

    func setContactSheet(_ visible: Bool) {
        contactHost?.view.removeFromSuperview()
        contactHost = nil
        webView?.isHidden = visible
        guard visible else {
            ensureDocumentHealthAfterReveal(delay: 0.35)
            return
        }
        handleVisibilityHidden()
        let host = NSHostingController(rootView: WebContactSheet(session: session) { [weak self] index in
            self?.session.setSidebar(.thumbnails)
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

    func actualSize() { fontScale = 1; storeZoom(1, fit: .actual); applyLiveStyle() }
    func zoomToFit() { fontScale = 1.15; storeZoom(fontScale, fit: .fitPage); applyLiveStyle() }
    func fitWidth() { fontScale = 1.15; storeZoom(fontScale, fit: .fitWidth); applyLiveStyle() }
    func zoom(by factor: Double) {
        fontScale = min(max(fontScale * factor, 0.6), 2.4)
        storeZoom(fontScale, fit: .custom)
        applyLiveStyle()
    }

    private func storeZoom(_ scale: Double, fit: FitMode) {
        guard publishesPosition else { return }
        session.rememberZoom(scale, fit: fit)
    }

    /// Restyles the page in place. A page still loading is styled by `didFinish`.
    func applyLiveStyle() {
        if spineLoaded { webView?.evaluateJavaScript(liveStyleScript()) }
        webView?.underPageBackgroundColor = pageBackgroundColor()
        let appearance = windowAppearance()
        if let window = view.window, window.appearance?.name != appearance?.name {
            window.appearance = appearance
        }
    }

    private func liveStyleScript() -> String {
        if session.isMarkdown {
            let options = markdownOptions()
            let variables = (try? JSONEncoder().encode(markdownVariables(options))).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            return "window.readerStyle && window.readerStyle(\(javaScriptString(options.theme)), \(variables), \(session.twoPages), \(javaScriptString(highlightCSS())));"
        }
        let appearance = epubAppearance()
        let family = appearance.font.isEmpty ? "inherit" : appearance.font
        return """
        document.body.style.fontSize = '\(16 * fontScale)px';
        document.body.style.fontFamily = '\(family)';
        document.body.style.lineHeight = '\(appearance.line)';
        document.body.style.margin = '\(appearance.margin)px auto';
        document.body.style.background = '\(appearance.background)';
        document.body.style.color = '\(appearance.foreground)';
        document.body.style.textAlign = '\(appearance.align)';
        window.readerTTSSetTheme && window.readerTTSSetTheme(\(javaScriptString(session.package.state.epubTheme)));
        """
    }

    private func pageBackgroundColor() -> NSColor {
        func rgb(_ hex: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        switch session.package.state.epubTheme {
        case "paper": return rgb(0xF4ECD8)
        case "quiet": return rgb(0xECECEC)
        case "night": return rgb(0x1C1C1E)
        default: return .textBackgroundColor
        }
    }

    func nextPage() { showSection(index: min(session.page, max(session.pageCount - 1, 0))) }
    func previousPage() { showSection(index: max(session.page - 2, 0)) }
    override func viewDidLayout() {
        super.viewDidLayout()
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

    private func refreshPaneTitle() {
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
        webView?.evaluateJavaScript("window.readerFind && window.readerFind('\(escaped)', \(forward), \(fresh))")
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
        webView.evaluateJavaScript("window.readerSelection && window.readerSelection()") { [weak self] result, _ in
            DispatchQueue.main.async {
                if let self, let object = result as? [String: Any], let text = object["text"] as? String, !text.isEmpty {
                    if let index = self.integer(object["index"]) { self.applySection(index) }
                    self.session.selection = SelectionContext(
                        text: text,
                        cfi: object["cfi"] as? String,
                        section: self.session.sectionTitle,
                        prefix: object["prefix"] as? String ?? "",
                        suffix: object["suffix"] as? String ?? "",
                        sentence: object["sentence"] as? String ?? text,
                        rects: []
                    )
                }
                completion()
            }
        }
    }

    func reveal(_ position: ReadingPosition) {
        if session.isMarkdown, let anchor = position.cfi.flatMap({ MarkdownAnchor(value: $0) }) {
            applySection(anchor.sectionIndex)
            scrollToAnchor(anchor.anchorID)
            if let quote = position.quote, !quote.isEmpty { flash(quote) }
            return
        }
        let index: Int
        if let cfi = position.cfi, let parsed = EPUBCFI(value: cfi), let spine = parsed.spineIndex {
            index = spine
        } else if let page = position.page {
            index = page - 1
        } else {
            return
        }
        pendingChapterScroll = position.scrollY
        showSection(index: index)
        if let quote = position.quote, !quote.isEmpty { flash(quote) }
    }

    func showInPane(_ position: ReadingPosition) {
        reveal(position)
    }

    func publishCurrentPosition() {
        guard publishesPosition else { return }
        applySection(displayedSpineIndex)
    }

    func consumePendingJump() {
        guard spineLoaded else { return }
        if let anchor = session.pendingAnchor {
            session.pendingAnchor = nil
            scrollToAnchor(anchor)
        }
        guard let link = session.pendingReaderLink else { return }
        session.pendingReaderLink = nil
        let quote = session.highlights.first { $0.id == link.id }?.quote ?? session.notes.first { $0.id == link.id }?.quote ?? ""
        if let location = link.location, let anchor = MarkdownAnchor(value: location) {
            reveal(ReadingPosition(cfi: anchor.rawValue))
        } else if let location = link.location, let cfi = EPUBCFI(value: location), let index = cfi.spineIndex {
            showSection(index: index)
        } else {
            scrollToCurrentSection()
        }
        if !quote.isEmpty { flash(quote) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        cancelLoadTimeout()
        pendingHiddenRecoveryReason = nil
        spineLoaded = true
        // Picks up anything chosen while the page was loading, before scrolling measures it.
        applyLiveStyle()
        resumeTTSAfterLoad()
        if let pending = session.pendingMarkReveal {
            session.pendingMarkReveal = nil
            pendingChapterScroll = pending.scrollY
            if let cfi = pending.cfi, let parsed = EPUBCFI(value: cfi), let spine = parsed.spineIndex {
                chapterIndex = spine
            } else if let page = pending.page {
                chapterIndex = max(page - 1, 0)
            }
        } else if session.pendingReaderLink != nil || session.pendingAnchor != nil {
            consumePendingJump()
        } else if pendingChapterScroll == nil {
            scrollToCurrentSection()
        }
        if isViewVisibleOnScreen {
            scheduleRenderHealthCheck(delay: 0.55)
        }
        if pendingChapterScroll != nil, let epub = session.epub, epub.spine.indices.contains(chapterIndex) {
            scrollToSpine(epub.spine[chapterIndex].id)
        }
        let generation = loadGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self, weak webView] in
            guard let self, let webView, webView === self.webView,
                  generation == self.loadGeneration, self.spineLoaded else { return }
            self.acceptSpineReports = true
            self.session.finishViewRestore()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard webView === self.webView else { return }
        handleNavigationFailure(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard webView === self.webView else { return }
        handleNavigationFailure(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView else { return }
        spineLoaded = false
        recoverBlankWebView(reason: "process-terminated")
    }

    private func handleNavigationFailure(_ error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
        spineLoaded = false
        recoverBlankWebView(reason: "navigation-error:\(nsError.code)")
    }

    private func scheduleRenderHealthCheck(delay: TimeInterval) {
        invalidateInFlightHealthProbes()
        let generation = loadGeneration
        let probeID = probeGeneration
        let item = DispatchWorkItem { [weak self] in
            self?.performRenderHealthCheck(generation: generation, probeID: probeID)
        }
        renderHealthWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func scheduleLoadTimeout(generation: Int, delay: TimeInterval, allowProgressGrace: Bool) {
        cancelLoadTimeout()
        let timeoutID = loadTimeoutGeneration
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, timeoutID == self.loadTimeoutGeneration else { return }
            self.loadTimeoutWorkItem = nil
            guard generation == self.loadGeneration, !self.spineLoaded, self.isViewVisibleOnScreen else { return }
            if allowProgressGrace, let webView = self.webView, webView.isLoading, webView.estimatedProgress > 0.15 {
                self.scheduleLoadTimeout(generation: generation, delay: 4.0, allowProgressGrace: false)
                return
            }
            self.recoverBlankWebView(reason: "load-timeout")
        }
        loadTimeoutWorkItem = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: timeout)
    }

    private func isWebLayerTreeHealthy(_ webView: WKWebView) -> Bool {
        guard let root = webView.layer, !root.isHidden, root.opacity > 0.01 else { return false }
        var stack: [(layer: CALayer, depth: Int, ancestorHidden: Bool)] = (root.sublayers ?? []).map { ($0, 1, false) }
        var sawDrawingRoot = false
        var drawingRootVisible = false
        var hasVisibleDeepLeaf = false
        while let item = stack.popLast() {
            let hidden = item.ancestorHidden || item.layer.isHidden || item.layer.opacity <= 0.01
            if let name = item.layer.name, name.hasPrefix("drawing area root") {
                sawDrawingRoot = true
                if !hidden { drawingRootVisible = true }
            }
            if let subs = item.layer.sublayers, !subs.isEmpty {
                for sub in subs { stack.append((sub, item.depth + 1, hidden)) }
            } else if item.depth >= 2, !hidden,
                      item.layer.bounds.width > 0, item.layer.bounds.height > 0 {
                hasVisibleDeepLeaf = true
            }
        }
        return sawDrawingRoot ? drawingRootVisible : hasVisibleDeepLeaf
    }

    private func performRenderHealthCheck(generation: Int, probeID: Int) {
        renderHealthWorkItem = nil
        guard generation == loadGeneration, probeID == probeGeneration,
              spineLoaded, let webView, isViewVisibleOnScreen else { return }
        if !isWebLayerTreeHealthy(webView) {
            recoverBlankWebView(reason: "layer-tree-hidden")
            return
        }
        let expectsContent = session.isMarkdown ? !(session.markdown?.sections.isEmpty ?? true) : !(session.epub?.spine.isEmpty ?? true)
        var settled = false
        let watchdog = DispatchWorkItem { [weak self, weak webView] in
            guard let self else { return }
            if probeID == self.probeGeneration { self.frameWatchdogWorkItem = nil }
            guard !settled, let webView, webView === self.webView,
                  generation == self.loadGeneration, probeID == self.probeGeneration,
                  self.isViewVisibleOnScreen else { return }
            settled = true
            self.recoverBlankWebView(reason: "frame-watchdog-timeout")
        }
        frameWatchdogWorkItem?.cancel()
        frameWatchdogWorkItem = watchdog
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: watchdog)
        let probe = """
        return await new Promise(resolve => {
          const height = document.documentElement ? document.documentElement.scrollHeight : 0;
          let done = false;
          const finish = ticked => {
            if (done) return;
            done = true;
            resolve({ ticked, height });
          };
          requestAnimationFrame(() => finish(true));
          setTimeout(() => finish(false), 900);
        });
        """
        webView.callAsyncJavaScript(probe, arguments: [:], in: nil, in: .page) { [weak self, weak webView] result in
            DispatchQueue.main.async {
                guard let self, !settled else { return }
                settled = true
                watchdog.cancel()
                if probeID == self.probeGeneration { self.frameWatchdogWorkItem = nil }
                guard let webView, webView === self.webView,
                      generation == self.loadGeneration, probeID == self.probeGeneration,
                      self.isViewVisibleOnScreen else { return }
                guard case .success(let value) = result, let info = value as? [String: Any] else {
                    self.recoverBlankWebView(reason: "frame-probe-failed")
                    return
                }
                let ticked = info["ticked"] as? Bool ?? false
                let height = (info["height"] as? NSNumber)?.doubleValue ?? 0
                if !ticked {
                    self.recoverBlankWebView(reason: "frame-frozen")
                } else if expectsContent, height < 20 {
                    self.recoverBlankWebView(reason: "empty-layout")
                } else if !self.isWebLayerTreeHealthy(webView) {
                    self.recoverBlankWebView(reason: "layer-tree-hidden-post-raf")
                } else {
                    self.recoveryAttempts = 0
                }
            }
        }
    }

    /// Rebuilds the WKWebView so WebKit spawns a fresh WebContent process if the previous one
    /// crashed, stalled, or got wedged with a hidden remote layer tree.
    private func recoverBlankWebView(reason: String) {
        guard view.window != nil else { return }
        if !isContainerVisibleOnScreen || (webView != nil && !isViewVisibleOnScreen) {
            pendingHiddenRecoveryReason = reason
            handleVisibilityHidden()
            return
        }
        guard recoveryAttempts < 2 else { return }
        pendingHiddenRecoveryReason = nil
        recoveryAttempts += 1
        NSLog("Reader: recovering WKWebView (%@, attempt %d)", reason, recoveryAttempts)
        installWebView()
        let generation = loadGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, generation == self.loadGeneration, self.webView != nil, self.view.window != nil else { return }
            self.loadDocument()
        }
    }

    /// The web view only ever shows the loaded document; every link leaves through here.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { return decisionHandler(.cancel) }
        // loadHTMLString arrives as `.other`; same-document fragments scroll in place.
        let sameDocument = url.fragment != nil && url.path == webView.url?.path && url.scheme == webView.url?.scheme
        if sameDocument || (navigationAction.navigationType == .other && navigationAction.targetFrame?.isMainFrame != false) {
            return decisionHandler(.allow)
        }
        decisionHandler(.cancel)
        guard navigationAction.navigationType == .linkActivated else { return }
        switch url.scheme?.lowercased() {
        case "http", "https", "mailto", "obsidian", "reader":
            NSWorkspace.shared.open(url)
        case "reader-wikilink":
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            openWikiLink(target: items.first { $0.name == "target" }?.value ?? "", heading: items.first { $0.name == "heading" }?.value)
        case LocalAssetSchemeHandler.scheme:
            // A relative Markdown link, such as [next](chapter-2.md#setup).
            guard BookKind.from(path: url.path) != nil else { return session.showToast("Can't open \(url.lastPathComponent)") }
            openWikiLink(target: relativeTarget(url.path), heading: url.fragment)
        case "file":
            // An EPUB link to another chapter.
            if let index = session.epub?.spine.firstIndex(where: { url.path.hasSuffix("/" + $0.href) }) { showSection(index: index) }
        default:
            break
        }
    }

    private func relativeTarget(_ path: String) -> String {
        path.hasPrefix(documentDirectory + "/") ? String(path.dropFirst(documentDirectory.count + 1)) : path
    }

    private func openWikiLink(target: String, heading: String?) {
        let resolution = MarkdownWikiLinkResolver.resolve(target: target, heading: heading, currentFilePath: session.bookURL.path, vaultRoot: session.vaultRoot, fs: LocalFileSystem())
        switch resolution {
        case .localHeading(let anchor):
            scrollToAnchor(anchor)
        case .file(let path, let anchor):
            NSDocumentController.shared.openDocument(withContentsOf: URL(fileURLWithPath: path), display: true) { [weak self] document, _, error in
                guard let document = document as? ReaderDocument else {
                    self?.session.showToast(error?.localizedDescription ?? "Couldn't open \(target)")
                    return
                }
                guard let anchor else { return }
                document.session?.pendingAnchor = anchor
                (document.windowControllers.first as? ReaderWindowController)?.consumePendingJump()
            }
        case .notFound(let target):
            session.showToast("Couldn't find \(target)")
        }
    }

    private func scrollToAnchor(_ anchor: String) {
        call("window.readerScrollToAnchor(anchor)", ["anchor": anchor])
    }

    private func call(_ body: String, _ arguments: [String: Any]) {
        webView?.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page, completionHandler: nil)
    }

    func currentPosition() -> ReadingPosition {
        let index = chapterIndex
        return ReadingPosition(
            page: index + 1,
            scrollY: chapterScroll,
            zoom: fontScale,
            cfi: session.currentLocation(),
            section: session.sectionTitle,
            quote: session.selection?.text
        )
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        if body["kind"] as? String == "tts-manual-scroll" {
            onManualScrollDuringTTS?()
            return
        }
        if body["kind"] as? String == "dismiss-bar" {
            (view.window?.windowController as? ReaderWindowController)?.dismissSelectionBar()
            return
        }
        if body["kind"] as? String == "copy", let code = body["code"] as? String {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code, forType: .string)
            session.showToast("Copied")
            return
        }
        if let kind = body["kind"] as? String, kind == "note" || kind == "open-highlight", let id = body["id"] as? String {
            if body["option"] as? Bool == true {
                (view.window?.windowController as? ReaderWindowController)?.openInPane(id: id)
                return
            }
            session.lastAnnotationHit = id
            session.openAnnotation(id)
            return
        }
        if body["kind"] as? String == "scroll" {
            if let fraction = body["scrollY"] as? Double { chapterScroll = fraction }
            if let index = integer(body["index"]) { chapterIndex = index }
            return
        }
        if body["kind"] as? String == "context-highlight" {
            webView?.contextHighlightID = body["id"] as? String
            return
        }
        if body["kind"] as? String == "spine" {
            guard acceptSpineReports, let index = integer(body["index"]) else { return }
            applySection(index)
            return
        }
        if body["kind"] as? String == "concept", let id = body["id"] as? String, let concept = session.concepts.first(where: { $0.id == id }) {
            let alert = NSAlert()
            alert.messageText = "\(concept.id) \(concept.title)"
            var detail: [String] = []
            if let claim = concept.claim { detail.append("Claim: \(claim)") }
            if let trap = concept.trap { detail.append("Trap: \(trap)") }
            alert.informativeText = detail.joined(separator: "\n")
            alert.addButton(withTitle: "Ask tutor about this")
            alert.addButton(withTitle: "Close")
            if alert.runModal() == .alertFirstButtonReturn {
                session.askAboutConcept(concept)
            }
            return
        }
        guard let text = body["text"] as? String else { return }
        if let index = integer(body["index"]) { applySection(index) }
        session.selection = SelectionContext(
            text: text,
            cfi: body["cfi"] as? String,
            section: session.sectionTitle,
            prefix: body["prefix"] as? String ?? "",
            suffix: body["suffix"] as? String ?? "",
            sentence: body["sentence"] as? String ?? text,
            rects: []
        )
        if let webView, let rect = cssSelectionRect(body["rect"], in: webView) {
            lastSelectionRect = rect
            if session.settings.showSelectionBar {
                (view.window?.windowController as? ReaderWindowController)?.showSelectionBar(relativeTo: rect, in: webView)
            }
        } else {
            lastSelectionRect = nil
        }
    }

    func showSection(index: Int) {
        guard index >= 0, index < session.pageCount else { return }
        applySection(index)
        guard hasLoadedDocument else { return }
        if let markdown = session.markdown {
            guard markdown.sections.indices.contains(index) else { return }
            scrollToAnchor(markdown.sections[index].anchorID)
        } else if let epub = session.epub, epub.spine.indices.contains(index) {
            if session.continuous && spineLoaded {
                scrollToSpine(epub.spine[index].id)
            } else {
                loadDocument()
            }
        }
    }

    private func scrollToCurrentSection() {
        guard session.isMarkdown || session.continuous else { return }
        let index = min(max(session.page - 1, 0), max(session.pageCount - 1, 0))
        // The top of a Markdown file includes its properties, so section one stays put.
        if session.isMarkdown && index == 0 { return applySection(0) }
        showSection(index: index)
    }

    private func scrollToSpine(_ id: String) {
        acceptSpineReports = false
        let escaped = id.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        if let fraction = pendingChapterScroll {
            pendingChapterScroll = nil
            let script = """
            (function() {
              const el = document.getElementById('spine-\(escaped)');
              const y = el ? el.offsetTop + el.offsetHeight * \(fraction) : document.body.scrollHeight * \(fraction);
              window.scrollTo(0, y);
            })();
            """
            webView?.evaluateJavaScript(script)
        } else {
            webView?.evaluateJavaScript("document.getElementById('spine-\(escaped)')?.scrollIntoView({block:'start'})")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            self?.acceptSpineReports = true
        }
    }

    private func applySection(_ index: Int) {
        let count: Int
        let title: String
        if let markdown = session.markdown {
            guard markdown.sections.indices.contains(index) else { return }
            count = markdown.sections.count
            title = markdown.sections[index].title
        } else if let epub = session.epub, epub.spine.indices.contains(index) {
            let placement = SpineChapters.placements(spine: epub.spine, toc: epub.toc)[index]
            count = epub.spine.count
            title = placement.title.isEmpty ? epub.spine[index].title : placement.title
        } else {
            return
        }
        displayedSpineIndex = index
        chapterIndex = index
        refreshPaneTitle()
        guard publishesPosition else { return }
        session.updatePage(index + 1, count: count, section: title)
    }

    private func flash(_ quote: String) {
        let literal = javaScriptString(quote)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.webView?.evaluateJavaScript("window.readerFlash && window.readerFlash(\(literal))")
        }
    }

    private func cssSelectionRect(_ value: Any?, in webView: WKWebView) -> NSRect? {
        guard let rect = value as? [String: Any] else { return nil }
        func number(_ key: String) -> CGFloat? {
            if let value = rect[key] as? NSNumber { return CGFloat(truncating: value) }
            return nil
        }
        guard let x = number("x"), let y = number("y"), let width = number("width"), let height = number("height"), width > 1, height > 1 else { return nil }
        if webView.isFlipped {
            return NSRect(x: x, y: y, width: width, height: height)
        }
        return NSRect(x: x, y: webView.bounds.height - y - height, width: width, height: height)
    }

    var noteHostView: NSView { webView ?? view }

    @discardableResult
    func dismissLookupIfShown() -> Bool {
        guard let popover = lookupPopover, popover.isShown else { return false }
        popover.performClose(nil)
        lookupPopover = nil
        session.dismissLookup()
        return true
    }

    func showLookup() {
        guard session.lookup != nil, view.window != nil else { return }
        lookupPopover?.performClose(nil)
        lookupPopover = nil
        let host = NSHostingController(rootView: LookupCard(session: session) { [weak self] in
            self?.lookupPopover?.performClose(nil)
            self?.lookupPopover = nil
            self?.session.dismissLookup()
        })
        host.sizingOptions = [.preferredContentSize]
        let popover = NSPopover()
        popover.contentViewController = host
        popover.behavior = .transient
        popover.animates = true
        let targetView = webView ?? view
        let anchorRect: NSRect
        if let rect = lastSelectionRect, targetView.bounds.intersects(rect) {
            anchorRect = rect
        } else {
            anchorRect = NSRect(x: targetView.bounds.midX - 1, y: targetView.bounds.midY - 1, width: 2, height: 2)
        }
        popover.show(relativeTo: anchorRect, of: targetView, preferredEdge: .maxY)
        lookupPopover = popover
    }

    /// Where the highlight for `id` is, in the web view's own coordinates. Scrolls it into view when
    /// it is off screen. Nil when the page does not show it.
    func noteRect(for id: String, completion: @escaping (NSRect?) -> Void) {
        guard let webView, spineLoaded else { return completion(nil) }
        let key = session.annotation(matching: id)?.id ?? id
        webView.callAsyncJavaScript(
            "return window.readerHighlightRect ? window.readerHighlightRect(id) : null;",
            arguments: ["id": key], in: nil, in: .page
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, let webView = self.webView, case .success(let value) = result else { return completion(nil) }
                completion(self.cssSelectionRect(value, in: webView))
            }
        }
    }

    func integer(_ value: Any?) -> Int? {
        if let number = value as? Int { return number }
        if let number = value as? NSNumber { return number.intValue }
        return nil
    }

    private func marginNoteScript() -> String {
        json(session.annotations.filter(\.hasNote).map { item -> [String: Any] in
            let rgb = HighlightPalette.rgb(item.color)
            let color = String(format: "#%02X%02X%02X", Int((rgb?.r ?? 0) * 255), Int((rgb?.g ?? 0) * 255), Int((rgb?.b ?? 0) * 255))
            return ["id": item.id, "quote": item.quote, "body": item.body, "color": color]
        })
    }

    /// Each highlight with the text around it, so a quote that repeats paints the right occurrence.
    private func highlightScript() -> String {
        let bodies = Dictionary(session.notes.map { ($0.id, $0.body) }, uniquingKeysWith: { first, _ in first })
        let byID = Dictionary(session.highlights.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // HighlightPaint scopes each mark to its own chapter so a repeated quote paints once.
        return json(HighlightPaint.marks(for: session.highlights).compactMap { mark -> [String: Any]? in
            guard !mark.quote.isEmpty, let highlight = byID[mark.id] else { return nil }
            var object: [String: Any] = [
                "id": highlight.id, "quote": mark.quote, "color": mark.color,
                "prefix": mark.prefix, "suffix": mark.suffix, "hasNote": highlight.noteID != nil,
                "body": highlight.noteID.flatMap { bodies[$0] } ?? "",
            ]
            if let chapter = mark.chapter { object["chapter"] = chapter }
            if let spine = mark.spineIndex { object["spine"] = spine }
            return object
        })
    }

    /// A JSON array literal; JSONSerialization escapes newlines and `</script>` slashes.
    private func json(_ value: [[String: Any]]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    private func epubAppearance() -> (font: String, line: String, margin: Int, background: String, foreground: String, align: String) {
        let state = session.package.state
        let font: String
        switch state.epubFont {
        case "New York": font = "\"New York\", serif"
        case "San Francisco": font = "-apple-system, sans-serif"
        case "Georgia": font = "Georgia, serif"
        case "Charter": font = "Charter, serif"
        case "Iowan": font = "\"Iowan Old Style\", serif"
        default: font = ""
        }
        let lines = ["1.4", "1.6", "1.9"]
        let margins = [24, 48, 80]
        let line = lines[min(max(state.epubLine, 0), 2)]
        let margin = margins[min(max(state.epubMargin, 0), 2)]
        switch state.epubTheme {
        case "paper": return (font, line, margin, "#f4ecd8", "#2b2118", state.epubJustify ? "justify" : "start")
        case "quiet": return (font, line, margin, "#ececec", "#1c1c1e", state.epubJustify ? "justify" : "start")
        case "night": return (font, line, margin, "#1c1c1e", "#f2f2f7", state.epubJustify ? "justify" : "start")
        default: return (font, line, margin, "transparent", "inherit", state.epubJustify ? "justify" : "start")
        }
    }

    private func conceptScript() -> String {
        let chapter = ChapterFiles.number(in: session.sectionTitle)
        let visible = session.concepts.filter { concept in
            guard session.showConceptMarkers else { return false }
            if session.continuous || session.isMarkdown { return true }
            return concept.chapter == nil || concept.chapter == chapter
        }
        let items = visible.map { concept -> String in
            let terms = concept.findTerms.map { term in
                let escaped = term.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                return "\"\(escaped)\""
            }.joined(separator: ",")
            let color: String
            switch MasteryFile.badge(session.mastery[concept.id]) {
            case .notStarted: color = "#8e8e93"
            case .learning: color = "#0a84ff"
            case .known: color = "#30d158"
            case .due: color = "#ff9f0a"
            }
            let chapterField = concept.chapter.map(String.init) ?? ""
            return "{\"id\":\"\(concept.id)\",\"color\":\"\(color)\",\"chapter\":\"\(chapterField)\",\"terms\":[\(terms)]}"
        }
        return "[\(items.joined(separator: ","))]"
    }

    private func loadDocument() {
        hasLoadedDocument = true
        loadGeneration += 1
        let generation = loadGeneration
        spineLoaded = false
        invalidateInFlightHealthProbes()
        cancelLoadTimeout()
        loadedLayout = pageLayout
        if session.isMarkdown { loadMarkdown(generation: generation) } else { loadSpine(generation: generation) }
    }

    private func markdownOptions() -> MarkdownRenderOptions {
        let state = session.package.state
        return MarkdownRenderOptions(
            documentDirectory: documentDirectory, vaultRoot: session.vaultRoot, theme: state.epubTheme, fontFamily: state.epubFont,
            fontScale: fontScale, lineHeight: ["1.4", "1.6", "1.9"][min(max(state.epubLine, 0), 2)],
            marginPx: [24, 48, 80][min(max(state.epubMargin, 0), 2)], justify: state.epubJustify, twoPages: session.twoPages
        )
    }

    /// The same custom properties `renderDocumentHTML` puts on the body.
    private func markdownVariables(_ options: MarkdownRenderOptions) -> [String: String] {
        let family = epubAppearance().font
        return [
            "--font-family": family.isEmpty ? "-apple-system, sans-serif" : family,
            "--font-scale": String(options.fontScale), "--line-height": options.lineHeight,
            "--page-margin": "\(options.marginPx)px", "--text-align": options.justify ? "justify" : "start",
        ]
    }

    private func highlightCSS() -> String {
        switch session.package.state.epubTheme {
        case "night": return HighlightAppearance.css(dark: true)
        case "paper", "quiet": return HighlightAppearance.css(dark: false)
        default: return HighlightAppearance.css(dark: false) + "\n@media (prefers-color-scheme: dark) {\n" + HighlightAppearance.css(dark: true) + "\n}"
        }
    }

    private func windowAppearance() -> NSAppearance? {
        switch session.package.state.epubTheme {
        case "night": return NSAppearance(named: .darkAqua)
        case "paper", "quiet": return NSAppearance(named: .aqua)
        default: return nil
        }
    }

    private func loadMarkdown(generation: Int) {
        guard let model = session.markdown, let webView else { return }
        acceptSpineReports = false
        let script = readerScript() + """

        window.readerStyle(null, null, \(session.twoPages), \(javaScriptString(highlightCSS())));
        """
        let html = MarkdownHTMLRenderer.renderDocumentHTML(model, options: markdownOptions(), injectedScript: script, fs: LocalFileSystem())
        if isViewVisibleOnScreen {
            scheduleLoadTimeout(generation: generation, delay: 6.0, allowProgressGrace: true)
        }
        webView.loadHTMLString(html, baseURL: LocalAssetSchemeHandler.url(for: session.bookURL))
    }

    /// Swaps only the article, so the page neither flashes nor loses its scroll position.
    private func reloadMarkdown(_ data: Data) {
        session.reloadMarkdown(data: data)
        (view.window?.windowController?.document as? ReaderDocument)?.bookDidChange(data)
        // The spoken plan indexes the old text, so it cannot survive the swap.
        if ttsBottomInset > 0 { onTTSContentInvalidated?() }
        guard hasLoadedDocument else { return }
        guard spineLoaded, let model = session.markdown else { return loadDocument() }
        let article = MarkdownHTMLRenderer.renderArticleHTML(model, options: markdownOptions(), fs: LocalFileSystem())
        call("window.readerReplaceArticle(article, JSON.parse(highlights), JSON.parse(notes), JSON.parse(concepts))", [
            "article": article, "highlights": highlightScript(), "notes": marginNoteScript(), "concepts": conceptScript(),
        ])
    }

    func javaScriptString(_ value: String) -> String {
        let data = (try? JSONEncoder().encode(value)) ?? Data("\"\"".utf8)
        return String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }

    private func loadSpine(generation: Int) {
        guard let epub = session.epub, let webView else { return }
        displayedSpineIndex = min(max(session.page - 1, 0), max(epub.spine.count - 1, 0))
        let items: [EPUBSpineItem]
        if session.continuous {
            items = epub.spine
        } else if session.twoPages {
            let start = max(session.page - 1, 0)
            items = Array(epub.spine.dropFirst(start).prefix(2))
        } else {
            let index = min(max(session.page - 1, 0), max(epub.spine.count - 1, 0))
            items = [epub.spine[index]]
            displayedSpineIndex = index
            if publishesPosition {
                session.sectionTitle = epub.spine[index].title
                session.updatePage(index + 1, count: epub.spine.count, section: epub.spine[index].title)
            }
        }
        let columns = session.twoPages && !session.continuous ? "column-count: 2; column-gap: 32px; height: 100vh;" : ""
        acceptSpineReports = false
        let placements = SpineChapters.placements(spine: epub.spine, toc: epub.toc)
        var body = ""
        for item in items {
            let index = epub.spine.firstIndex(where: { $0.id == item.id }) ?? 0
            let chapter = placements.indices.contains(index) ? placements[index].chapter : nil
            body += "<section id=\"spine-\(item.id)\" data-index=\"\(index)\" data-chapter=\"\(chapter.map(String.init) ?? "")\">\(spineSectionHTML(item, in: epub))</section>"
        }
        let target = min(max(session.page - 1, 0), max(epub.spine.count - 1, 0))
        applySection(target)
        let appearance = epubAppearance()
        let css = """
        body { font: \(16 * fontScale)px \(appearance.font.isEmpty ? "inherit" : appearance.font); line-height: \(appearance.line); margin: \(appearance.margin)px auto; max-width: \(session.twoPages ? 920 : 680)px; \(columns) background: \(appearance.background); color: \(appearance.foreground); text-align: \(appearance.align); }
        \(HighlightAppearance.css(dark: false))
        @media (prefers-color-scheme: dark) {
        \(HighlightAppearance.css(dark: true))
        }
        h2 { overflow-wrap: anywhere; }
        .reader-word { border-bottom: 1.5px dotted #666; }
        \(WebAnnotationScript.css)
        .reader-concept { border-bottom: 1px solid #8e8e93; cursor: pointer; }
        .reader-badge { font: 10px -apple-system, sans-serif; margin-left: 3px; color: #8e8e93; cursor: pointer; }
        .reader-flash { background: #ffe08a; transition: background 1s; }
        """
        let html = """
        <!doctype html><html><head><meta charset="utf-8"><style>\(css)</style></head><body>
        \(body)
        <script>\(readerScript())</script></body></html>
        """
        if isViewVisibleOnScreen {
            scheduleLoadTimeout(generation: generation, delay: 6.0, allowProgressGrace: true)
        }
        if let root = session.epubRoot {
            webView.loadHTMLString(html, baseURL: root)
        } else {
            webView.loadHTMLString(html, baseURL: nil)
        }
    }

    /// What goes inside a spine item's `<section>`: a heading when the chapter has none, then its body.
    func spineSectionHTML(_ item: EPUBSpineItem, in epub: EPUBBook) -> String {
        let html = epub.xhtml(for: item.href) ?? "<p>Missing \(item.href)</p>"
        let heading = EPUBHeading.hasHeading(xhtml: html) ? "" : "<h2>\(item.title)</h2>"
        return heading + html
    }

    /// Selection, highlights, notes, concepts, and scroll reporting for both document kinds.
    private func readerScript() -> String {
        return WebTTSScript.source + "\n" + WebAnnotationScript.source + "\n" + """
        const sections = [...document.querySelectorAll("section[id^='spine-']")];
        if (sections.length) {
          const observer = new IntersectionObserver(entries => {
            const visible = entries.filter(entry => entry.isIntersecting).sort((a, b) => b.intersectionRatio - a.intersectionRatio)[0];
            if (!visible) return;
            const index = Number(visible.target.dataset.index || 0);
            if (window.webkit && window.webkit.messageHandlers.reader) window.webkit.messageHandlers.reader.postMessage({kind: "spine", index});
          }, { root: null, threshold: [0.2, 0.5] });
          sections.forEach(section => observer.observe(section));
        }
        let reportScroll = () => {
          const sections = [...document.querySelectorAll("section[id^='spine-']")];
          const y = window.scrollY || 0;
          let index = 0;
          let scrollY = 0;
          for (const section of sections) {
            const top = section.offsetTop;
            const height = section.offsetHeight || 1;
            if (y + 8 >= top && y < top + height) {
              index = Number(section.dataset.index || 0);
              scrollY = Math.min(1, Math.max(0, (y - top) / height));
              break;
            }
          }
          if (window.webkit && window.webkit.messageHandlers.reader) {
            window.webkit.messageHandlers.reader.postMessage({kind: "scroll", index, scrollY});
          }
        };
        let sectionTick = false;
        window.addEventListener("scroll", () => {
          if (sectionTick) return;
          sectionTick = true;
          requestAnimationFrame(() => {
            sectionTick = false;
            const all = [...document.querySelectorAll("section[data-tts-section]")];
            if (!all.length) return;
            const passed = all.filter(section => section.getBoundingClientRect().top <= window.innerHeight * 0.3);
            const current = passed.length ? passed[passed.length - 1] : all[0];
            window.webkit.messageHandlers.reader.postMessage({kind: "spine", index: Number(current.dataset.ttsSection)});
          });
        });
        window.readerScrollToAnchor = function(anchor) {
          const target = document.getElementById(anchor) || document.querySelector('section[data-anchor="' + CSS.escape(anchor) + '"]');
          if (!target) return;
          for (let el = target; el; el = el.parentElement) if (el.tagName === "DETAILS") el.open = true;
          target.scrollIntoView({behavior: "smooth", block: "start"});
        };
        window.readerStyle = function(theme, variables, columns, highlightCSS) {
          if (theme) { document.body.dataset.theme = theme; if (window.readerTTSSetTheme) window.readerTTSSetTheme(theme); }
          Object.entries(variables || {}).forEach(([key, value]) => document.body.style.setProperty(key, value));
          const article = document.getElementById("reader-md-article");
          if (article) {
            article.style.columnCount = columns ? "2" : "auto";
            document.body.style.maxWidth = columns ? "1400px" : "720px";
          }
          let style = document.getElementById("reader-app-style");
          if (!style) {
            style = document.createElement("style");
            style.id = "reader-app-style";
            document.head.appendChild(style);
          }
          const nextCSS = highlightCSS + " " + \(javaScriptString(WebAnnotationScript.css)) + " .reader-concept { border-bottom: 1px solid #8e8e93; cursor: pointer; } .reader-badge { font: 10px -apple-system, sans-serif; margin-left: 3px; color: #8e8e93; cursor: pointer; } .reader-flash { background: #ffe08a; transition: background 1s; } pre { position: relative; } .reader-copy { position: absolute; right: 8px; bottom: 8px; font: 11px -apple-system, sans-serif; opacity: 0; cursor: pointer; } pre:hover .reader-copy, .reader-copy:focus { opacity: 1; }";
          // Reassigning identical CSS would re-parse the sheet and restyle the whole page.
          if (style.textContent !== nextCSS) style.textContent = nextCSS;
        };
        window.readerAddCopyButtons = function() {
          document.querySelectorAll("#reader-md-article pre").forEach(pre => {
            const button = document.createElement("button");
            button.className = "reader-copy";
            button.dataset.ttsExclude = "true";
            button.textContent = "Copy";
            button.addEventListener("click", () => window.webkit.messageHandlers.reader.postMessage({kind: "copy", code: pre.querySelector("code").textContent}));
            pre.appendChild(button);
          });
        };
        window.readerAddCopyButtons();
        window.readerReplaceArticle = function(html, highlights, notes, concepts) {
          const x = window.scrollX, y = window.scrollY;
          if (window.readerTTSReset) window.readerTTSReset();
          const article = document.getElementById("reader-md-article");
          const open = [...article.querySelectorAll("details")].map(el => el.open);
          article.style.minHeight = article.offsetHeight + "px";
          article.innerHTML = html;
          const details = article.querySelectorAll("details");
          if (details.length === open.length) details.forEach((el, i) => { el.open = open[i]; });
          article.style.minHeight = "";
          window.readerAddCopyButtons();
          window.readerPaint(highlights);
          window.readerMarginNotes(notes);
          window.readerPaintConcepts(concepts);
          window.scrollTo(x, y);
        };
        document.addEventListener("scroll", () => {
          if (window.webkit && window.webkit.messageHandlers.reader) window.webkit.messageHandlers.reader.postMessage({kind: "dismiss-bar"});
          reportScroll();
        }, true);
        document.addEventListener("mouseup", () => {
          const value = window.readerSelection();
          if (value && window.webkit && window.webkit.messageHandlers.reader) window.webkit.messageHandlers.reader.postMessage(value);
        });
        function tokenAt(text, at, length) {
          const word = /[0-9A-Za-z'’]/;
          if (at > 0 && word.test(text[at - 1])) return false;
          if (at + length < text.length && word.test(text[at + length])) return false;
          return true;
        }
        function findTerm(text, term) {
          const lower = text.toLowerCase();
          const needle = term.toLowerCase();
          let from = 0;
          while (from < lower.length) {
            const at = lower.indexOf(needle, from);
            if (at < 0) return -1;
            if (tokenAt(text, at, needle.length)) return at;
            from = at + needle.length;
          }
          return -1;
        }
        window.readerFind = function(query, forward, fresh) {
          if (!query) return false;
          const needle = query.toLowerCase();
          const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
          const hits = [];
          while (walker.nextNode()) {
            const node = walker.currentNode;
            const hay = (node.nodeValue || "").toLowerCase();
            let from = 0;
            while (from < hay.length) {
              const at = hay.indexOf(needle, from);
              if (at < 0) break;
              hits.push({node: node, at: at, end: at + needle.length});
              from = at + needle.length;
            }
          }
          if (!hits.length) return false;
          const selection = window.getSelection();
          const atStart = window.scrollY <= 8 && (!selection || !selection.rangeCount || selection.isCollapsed);
          let index = forward ? 0 : hits.length - 1;
          if (!(fresh && atStart) && selection && selection.rangeCount && selection.focusNode) {
            const cursorNode = selection.focusNode;
            const backEdge = Math.min(selection.anchorOffset || 0, selection.focusOffset || 0);
            const forwardEdge = Math.max(selection.anchorOffset || 0, selection.focusOffset || 0);
            const cursorOffset = fresh ? backEdge : (forward ? forwardEdge : backEdge);
            const step = forward ? 1 : -1;
            let found = -1;
            for (let i = forward ? 0 : hits.length - 1; i >= 0 && i < hits.length; i += step) {
              const hit = hits[i];
              let take = false;
              if (hit.node === cursorNode) {
                take = forward ? hit.at >= cursorOffset : hit.end <= cursorOffset;
              } else if (cursorNode.compareDocumentPosition) {
                const position = cursorNode.compareDocumentPosition(hit.node);
                take = forward
                  ? (position & Node.DOCUMENT_POSITION_FOLLOWING) !== 0
                  : (position & Node.DOCUMENT_POSITION_PRECEDING) !== 0;
              }
              if (take) { found = i; break; }
            }
            if (found >= 0) index = found;
          }
          const hit = hits[index];
          const range = document.createRange();
          range.setStart(hit.node, hit.at);
          range.setEnd(hit.node, Math.min(hit.end, (hit.node.nodeValue || "").length));
          const sel = window.getSelection();
          sel.removeAllRanges();
          sel.addRange(range);
          const holder = hit.node.parentElement;
          if (holder && holder.scrollIntoView) holder.scrollIntoView({block: "center"});
          return true;
        };
        window.readerPaint(\(highlightScript()));
        window.readerMarginNotes(\(marginNoteScript()));
        window.readerPaintConcepts = function(concepts) {
          concepts.forEach(concept => {
            const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
            const nodes = [];
            while (walker.nextNode()) nodes.push(walker.currentNode);
            nodes.forEach(node => {
              if (!node.nodeValue || !node.parentNode || node.parentNode.closest && node.parentNode.closest(".reader-concept")) return;
              const section = node.parentElement && node.parentElement.closest && node.parentElement.closest("section[data-chapter]");
              const sectionChapter = section ? (section.dataset.chapter || "") : "";
              if (concept.chapter && sectionChapter !== concept.chapter) return;
              for (const term of concept.terms) {
                const at = findTerm(node.nodeValue, term);
                if (at < 0) continue;
                const span = document.createElement("span");
                span.className = "reader-concept";
                span.dataset.id = concept.id;
                span.style.borderBottomColor = concept.color;
                span.textContent = node.nodeValue.slice(at, at + term.length);
                const badge = document.createElement("sup");
                badge.className = "reader-badge";
                badge.dataset.id = concept.id;
                badge.style.color = concept.color;
                badge.textContent = concept.id;
                const text = node.nodeValue;
                node.parentNode.insertBefore(document.createTextNode(text.slice(0, at)), node);
                node.parentNode.insertBefore(span, node);
                node.parentNode.insertBefore(badge, node);
                node.parentNode.insertBefore(document.createTextNode(text.slice(at + term.length)), node);
                node.parentNode.removeChild(node);
                break;
              }
            });
          });
          if (window.readerTTSInvalidate) window.readerTTSInvalidate();
        };
        window.readerPaintConcepts(\(conceptScript()));
        window.readerTTSSetTheme(\(javaScriptString(session.package.state.epubTheme)));
        const reportContextHighlight = event => {
          const painted = event.target && event.target.closest && event.target.closest("span[data-annotation-id]");
          if (window.webkit) window.webkit.messageHandlers.reader.postMessage({kind: "context-highlight", id: painted ? painted.dataset.annotationId : null});
        };
        document.addEventListener("mousedown", event => {
          if (event.button === 2 || event.ctrlKey) reportContextHighlight(event);
        }, true);
        document.addEventListener("contextmenu", reportContextHighlight, true);
        document.addEventListener("click", event => {
          const glyph = event.target.closest && event.target.closest(".reader-glyph");
          if (glyph && glyph.dataset.id && window.webkit) {
            window.webkit.messageHandlers.reader.postMessage({kind: "note", id: glyph.dataset.id, option: !!event.altKey});
            return;
          }
          // A click on a highlight opens its note; a drag that ends on one is a selection.
          const painted = event.target.closest && event.target.closest("span[data-annotation-id]");
          const selection = window.getSelection && window.getSelection();
          if (painted && painted.dataset.annotationId && (!selection || selection.isCollapsed) && window.webkit) {
            window.webkit.messageHandlers.reader.postMessage({kind: "open-highlight", id: painted.dataset.annotationId});
            return;
          }
          const el = event.target.closest && event.target.closest(".reader-concept, .reader-badge");
          if (!el || !el.dataset.id || !window.webkit) return;
          window.webkit.messageHandlers.reader.postMessage({kind: "concept", id: el.dataset.id});
        });
        """
    }
}
