import AppKit
import PDFKit
import ReaderCore
import SwiftUI

/// The document view is a PDFView, not a SwiftUI scroll view. Pinch zoom, continuous
/// scroll, and page navigation are PDFKit's. Reader only draws annotations and note
/// markers on top and lets hits fall through everywhere except those controls.
final class PDFContainerViewController: NSViewController {
    let session: ReaderSession
    /// Only the active pane writes the shared page, zoom, and find hits.
    var publishesPosition = true
    var ownsFindSession = false
    private var lockedFit: FitMode?
    private var lockedZoom: Double?
    let pdfView = ReaderPDFView()
    private let overlay = NoteOverlay()
    private let titleStrip = PaneTitleStrip()
    private var findBar: NSSearchField { titleStrip.findField }
    private var stripTop: NSLayoutConstraint?
    let ttsOverlay = PDFTTSOverlay()
    var onManualScrollDuringTTS: (() -> Void)?
    /// The player is open, so scrolls the user makes detach follow-text.
    var ttsSessionActive = false
    var ttsProgrammaticUntil = Date.distantPast
    /// True only while the bridge is inside its own synchronous scroll call.
    var isProgrammaticScrolling = false
    /// Kept so a rebuilt scroll view gets the player's padding back.
    var ttsBottomInset: CGFloat = 0
    var ttsSentenceCache: (pageIndex: Int, range: NSRange, rects: [NSRect])?
    var ttsFollowPlanner = TTSFollowPlanner()
    var ttsScrollSpring = TTSScrollSpring()
    var ttsScrollLastTick: CFTimeInterval = 0
    var ttsScrollExpectedY: CGFloat = 0
    var ttsScrollTimer: Timer?
    private weak var observedClip: NSClipView?
    private var observesScrolling = false
    private var matches: [PDFSelection] = []
    private var pendingSearchHits: [SearchHit] = []
    private var findFlushTimer: Timer?
    private var matchIndex = 0
    private var pickInitialMatch = false
    private var lastFindQuery = ""
    private var findCommitted = false
    private var contactHost: NSHostingController<ContactSheetView>?
    private var annotations: [PDFAnnotation] = []
    private var highlightIDs: [ObjectIdentifier: String] = [:]
    private let lookupPopover = LookupPopoverController()

    private var didRestorePosition = false
    private var didFinishOpeningLayout = false
    private var didEmitFirstDrawn = false
    private var applyingJump = false
    private var stickJump: PDFJump?
    /// 1-based page from a mark/link reveal. Kept until PDFKit reports that page
    /// so a closed-book jump to body page 3 cannot show "Page 2" in the subtitle.
    private var pinnedRevealPage: Int?
    private var suppressScaleSave = false
    private var lastFitSize: CGSize = .zero

    init(session: ReaderSession) {
        self.session = session
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = NSView()
        pdfView.translatesAutoresizingMaskIntoConstraints = false
        pdfView.autoScales = false
        pdfView.displayDirection = .vertical
        pdfView.displaysPageBreaks = true
        pdfView.displayBox = .mediaBox
        pdfView.backgroundColor = .windowBackgroundColor
        pdfView.minScaleFactor = 0.1
        pdfView.maxScaleFactor = 8
        pdfView.setAccessibilityIdentifier(AccessibilityID.readerSurface)
        pdfView.setAccessibilityLabel("Document content")
        // Each pane owns a document. A shared PDFDocument only redraws annotations in one PDFView.
        let doc = PDFDocument(data: session.bookData) ?? session.pdfDocument
        if let password = session.pdfPassword, doc?.isLocked == true {
            _ = doc?.unlock(withPassword: password)
        }
        pdfView.document = doc
        applyDisplayedRotations()
        view.addSubview(pdfView)
        // Below the note overlay so glyphs and cards stay on top of the spoken sentence.
        ttsOverlay.pdfView = pdfView
        ttsOverlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(ttsOverlay)
        overlay.pdfView = pdfView
        overlay.session = session
        overlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(overlay)
        findBar.target = self
        findBar.action = #selector(findFromBar)
        (findBar.cell as? NSActionCell)?.sendsActionOnEndEditing = false
        titleStrip.onPrevious = { [weak self] in self?.findPrevious() }
        titleStrip.onNext = { [weak self] in self?.findNext() }
        titleStrip.onClose = { [weak self] in self?.dismissFind() }
        view.addSubview(titleStrip)
        let stripConstraint = titleStrip.topAnchor.constraint(equalTo: view.topAnchor)
        stripTop = stripConstraint
        NSLayoutConstraint.activate([
            titleStrip.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            titleStrip.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stripConstraint,
            pdfView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pdfView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            pdfView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            pdfView.topAnchor.constraint(equalTo: titleStrip.bottomAnchor),
            ttsOverlay.leadingAnchor.constraint(equalTo: pdfView.leadingAnchor),
            ttsOverlay.trailingAnchor.constraint(equalTo: pdfView.trailingAnchor),
            ttsOverlay.topAnchor.constraint(equalTo: pdfView.topAnchor),
            ttsOverlay.bottomAnchor.constraint(equalTo: pdfView.bottomAnchor),
            overlay.leadingAnchor.constraint(equalTo: pdfView.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: pdfView.trailingAnchor),
            overlay.topAnchor.constraint(equalTo: pdfView.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: pdfView.bottomAnchor),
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
        applyDisplayMode()
        // Do not scale here. bounds are still zero, and PDFView would stick at minScaleFactor (10%).
        NotificationCenter.default.addObserver(self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: pdfView)
        NotificationCenter.default.addObserver(self, selector: #selector(foundMatch(_:)), name: .PDFDocumentDidFindMatch, object: pdfView.document)
        NotificationCenter.default.addObserver(self, selector: #selector(findFinished(_:)), name: .PDFDocumentDidEndFind, object: pdfView.document)
        NotificationCenter.default.addObserver(self, selector: #selector(scaleChanged), name: .PDFViewScaleChanged, object: pdfView)
        pdfView.onMouseUp = { [weak self] in self?.captureSelection() }
        pdfView.highlightIDAt = { [weak self] point in self?.highlightID(atViewPoint: point) }
        pdfView.onOpenHighlight = { [weak self] id, option in
            guard let self else { return }
            if option {
                (self.view.window?.windowController as? ReaderWindowController)?.openInPane(id: id)
                return
            }
            self.session.lastAnnotationHit = id
            self.session.openAnnotation(id)
        }
        pdfView.session = session
        pdfView.prepareSelection = { [weak self] in self?.captureSelection(showBar: false) }
        pdfView.onReadAloud = { [weak self] point in self?.readAloud(at: point) }
        pdfView.isTTSActive = { [weak self] in self?.ttsSessionActive ?? false }
        pdfView.onTTSMouseDown = { [weak self] in
            self?.cancelTTSScrollAnimation()
            self?.dismissSelectionBar()
        }
        pdfView.onTTSClickSeek = { [weak self] point in
            self?.dismissSelectionBar()
            // A click on blank paper must not restart from the top of the view.
            self?.readAloud(at: point, fallingBackToViewport: false)
        }
        pdfView.containsSelectionAt = { [weak self] point in self?.selectionContains(point) ?? false }
        NotificationCenter.default.addObserver(self, selector: #selector(visiblePagesChanged), name: .PDFViewVisiblePagesChanged, object: pdfView)
        pdfView.beginFind = { [weak self] in self?.toggleFind() }
        pdfView.onPageDrawn = { [weak self] in self?.emitFirstDrawnIfNeeded() }
        session.watchAnnotations(self) { [weak self] in
            self?.refreshAnnotations()
        }
        refreshAnnotations()
        setPaneActive(publishesPosition)
    }

    deinit {
        findFlushTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
        session.unwatchAnnotations(self)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // A resize re-flows the clip view; that is not the user scrolling.
        if ttsSessionActive { beginTTSProgrammaticScroll(0.3) }
        placePDFBelowToolbar()
        applyFittingScale()
        ttsOverlay.needsDisplay = true
        scheduleFirstDrawnCheckIfNeeded()
    }

    private func scheduleFirstDrawnCheckIfNeeded() {
        guard !didEmitFirstDrawn,
              view.window != nil,
              pdfView.document != nil,
              pdfView.bounds.width > 0,
              !pdfView.visiblePages.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            self?.emitFirstDrawnIfNeeded()
        }
    }

    private func emitFirstDrawnIfNeeded() {
        guard !didEmitFirstDrawn,
              pdfView.document != nil,
              !pdfView.visiblePages.isEmpty else { return }
        didEmitFirstDrawn = true
        ReaderSignals.emit(
            ReaderSignals.pageFirstDrawn,
            object: self,
            document: session.bookURL.path,
            info: [
                "kind": "pdf",
                "page": "\(displayedPageNumber())",
            ]
        )
    }

    /// The PDF scroll view fills the full-height pane, which runs under the toolbar.
    /// Move the view down so the page starts at the bottom edge of the bar.
    private func placePDFBelowToolbar() {
        guard let window = view.window, let constraint = stripTop else { return }
        let topInWindow = view.convert(view.bounds, to: nil).maxY
        let overlap = topInWindow - window.contentLayoutRect.maxY
        let constant = overlap > 0.5 ? overlap : 0
        if abs(constraint.constant - constant) > 0.5 {
            constraint.constant = constant
        }
        refreshPaneTitle()
        if let scroll = enclosingScrollClip(in: pdfView)?.enclosingScrollView {
            scroll.automaticallyAdjustsContentInsets = false
            if scroll.contentInsets.top != 0 {
                var insets = scroll.contentInsets
                insets.top = 0
                scroll.contentInsets = insets
            }
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        // Layout during appearance can still be short of the final window size.
        lastFitSize = .zero
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.applyFittingScale(force: true)
            self.restorePositionOnce()
            if let stickJump = self.stickJump {
                self.showJump(stickJump, flash: false)
            }
            self.stickJump = nil
            self.didFinishOpeningLayout = true
        }
        observesScrolling = true
        observeScrollClip()
    }

    /// PDFKit can rebuild its scroll views, so this follows the current one.
    private func observeScrollClip() {
        guard observesScrolling, let clip = enclosingScrollClip(in: pdfView) else { return }
        if ttsBottomInset > 0 { applyTTSBottomInset(to: clip) }
        guard clip !== observedClip else { return }
        let center = NotificationCenter.default
        if let old = observedClip {
            center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: old)
            if let scroll = old.enclosingScrollView {
                center.removeObserver(self, name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            }
        }
        observedClip = clip
        clip.postsBoundsChangedNotifications = true
        center.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
        if let scroll = clip.enclosingScrollView {
            center.addObserver(self, selector: #selector(userBeganScrolling), name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        }
    }

    @objc private func visiblePagesChanged() {
        ttsOverlay.needsDisplay = true
    }

    /// Fit modes track the view size, the way Preview's Zoom to Fit does.
    /// Actual size and a custom scale are applied once, after the view has a real size.
    func applyFittingScale(force: Bool = false) {
        guard view.window != nil else { return }
        let bounds = pdfView.bounds
        guard bounds.width > 160, bounds.height > 160, pdfView.document != nil else { return }
        // Restore a pending mark (or saved place) before capturing the destination
        // used to hold the page across a scale change. Otherwise the pre-restore
        // page 1 (or a 0-based neighbor) is fitted back into view and the subtitle
        // shows the wrong page.
        if session.pendingMarkReveal != nil || !didRestorePosition {
            restorePositionOnce()
        }
        let anchored = pdfView.currentDestination
        let mode: FitMode = {
            if !publishesPosition, let lockedFit { return lockedFit }
            return session.hasSavedViewState ? session.fitMode : .fitPage
        }()
        switch mode {
        case .fitPage:
            guard force || bounds.size != lastFitSize else {
                restorePositionOnce()
                return
            }
            lastFitSize = bounds.size
            suppressScaleSave = true
            pdfView.autoScales = true
            let fit = pdfView.scaleFactorForSizeToFit
            if fit.isFinite, fit > 0.05 {
                pdfView.scaleFactor = fit
            }
            pdfView.autoScales = true
            suppressScaleSave = false
            storeZoom(pdfView.scaleFactor, fit: .fitPage)
        case .fitWidth:
            guard bounds.size != lastFitSize else {
                restorePositionOnce()
                return
            }
            lastFitSize = bounds.size
            fitWidth()
        case .actual:
            guard lastFitSize == .zero else {
                restorePositionOnce()
                return
            }
            lastFitSize = bounds.size
            suppressScaleSave = true
            pdfView.autoScales = false
            pdfView.scaleFactor = 1
            suppressScaleSave = false
        case .custom:
            guard lastFitSize == .zero else {
                restorePositionOnce()
                return
            }
            lastFitSize = bounds.size
            suppressScaleSave = true
            pdfView.autoScales = false
            let scale = min(max(lockedZoom ?? session.zoom, 0.25), pdfView.maxScaleFactor)
            pdfView.scaleFactor = scale
            suppressScaleSave = false
        }
        // A deep link is applied after the scale change. Snapping back to the
        // pre-scale destination would put a vault link on the saved page.
        if stickJump == nil, let anchored {
            suppressScaleSave = true
            pdfView.go(to: anchored)
            suppressScaleSave = false
        }
        restorePositionOnce()
        if let stickJump {
            showJump(stickJump, flash: false)
        }
    }

    private func restorePositionOnce() {
        if let pending = session.pendingMarkReveal {
            guard pdfView.bounds.width > 160, pdfView.document != nil else { return }
            session.pendingMarkReveal = nil
            didRestorePosition = true
            reveal(pending)
            pinPageFromMark(pending)
            session.finishViewRestore()
            return
        }
        guard publishesPosition else {
            didRestorePosition = true
            return
        }
        guard !didRestorePosition else { return }
        guard pdfView.bounds.width > 160, pdfView.document != nil else { return }
        didRestorePosition = true
        if session.pendingReaderLink != nil {
            applyPendingLinkNow()
            session.finishViewRestore()
            return
        }
        if session.hasSavedViewState {
            let state = session.package.state
            reveal(ReadingPosition(page: state.page, scrollY: state.scrollY, zoom: nil))
        }
        session.finishViewRestore()
    }

    override func viewWillDisappear() {
        capturePositionForSave()
        super.viewWillDisappear()
    }

    func capturePositionForSave() {
        guard publishesPosition else { return }
        session.rememberScroll(currentPosition())
    }

    func freezeLayout() {
        lockedFit = session.fitMode
        lockedZoom = Double(pdfView.scaleFactor)
    }

    func publishCurrentPosition() {
        guard let page = pdfView.currentPage, let document = pdfView.document else { return }
        let index = document.index(for: page)
        guard index != NSNotFound else { return }
        let number = index + 1
        session.updatePage(number, count: document.pageCount, section: outlineTitle(atPage: number))
        session.rememberZoom(Double(pdfView.scaleFactor), fit: lockedFit ?? session.fitMode)
        session.rememberScroll(currentPosition())
    }

    /// The last outline entry at or before `number`. Entries without a page never match.
    private func outlineTitle(atPage number: Int) -> String? {
        session.outline.last { row in row.page.map { $0 <= number } ?? false }?.title
    }

    private func dismissSelectionBar() {
        (view.window?.windowController as? ReaderWindowController)?.dismissSelectionBar()
    }

    private func storeZoom(_ scale: CGFloat, fit: FitMode) {
        lockedFit = fit
        lockedZoom = Double(scale)
        guard publishesPosition else { return }
        session.rememberZoom(Double(scale), fit: fit)
    }

    func applyDisplayMode() {
        // Re-laying out the pages is not the reader scrolling away from the voice.
        if ttsSessionActive { beginTTSProgrammaticScroll() }
        switch (session.continuous, session.twoPages) {
        case (true, false): pdfView.displayMode = .singlePageContinuous
        case (false, false): pdfView.displayMode = .singlePage
        case (true, true): pdfView.displayMode = .twoUpContinuous
        case (false, true): pdfView.displayMode = .twoUp
        }
        ttsOverlay.needsDisplay = true
        // The new layout exists only after this pass.
        DispatchQueue.main.async { [weak self] in
            self?.observeScrollClip()
            self?.ttsOverlay.needsDisplay = true
        }
    }

    func setContactSheet(_ visible: Bool) {
        contactHost?.view.removeFromSuperview()
        contactHost = nil
        pdfView.isHidden = visible
        overlay.isHidden = visible
        ttsOverlay.isHidden = visible
        guard visible, let document = session.pdfDocument else { return }
        let host = NSHostingController(rootView: ContactSheetView(document: document, session: session) { [weak self] page in
            self?.session.setSidebar(.thumbnails)
            self?.reveal(ReadingPosition(page: page))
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

    func actualSize() {
        suppressScaleSave = true
        pdfView.autoScales = false
        pdfView.scaleFactor = 1
        suppressScaleSave = false
        storeZoom(1, fit: .actual)
    }

    func zoomToFit() {
        suppressScaleSave = true
        pdfView.autoScales = true
        suppressScaleSave = false
        storeZoom(pdfView.scaleFactor, fit: .fitPage)
    }

    func fitWidth() {
        pdfView.autoScales = false
        guard let page = pdfView.currentPage else { return }
        let width = page.bounds(for: pdfView.displayBox).width
        let available = pdfView.bounds.width - 24
        guard width > 1, available > 80 else { return }
        suppressScaleSave = true
        pdfView.scaleFactor = available / width
        suppressScaleSave = false
        storeZoom(pdfView.scaleFactor, fit: .fitWidth)
    }

    func zoomIn() { pdfView.zoomIn(nil) }
    func zoomOut() { pdfView.zoomOut(nil) }

    func zoomToSelection() {
        guard let selection = pdfView.currentSelection, let page = selection.pages.first else { return }
        let bounds = selection.bounds(for: page)
        pdfView.autoScales = false
        let size = pdfView.bounds.size
        let factor = min(size.width / max(bounds.width, 1), size.height / max(bounds.height, 1)) * 0.9
        pdfView.scaleFactor = min(max(factor, pdfView.minScaleFactor), pdfView.maxScaleFactor)
        pdfView.go(to: bounds, on: page)
        storeZoom(pdfView.scaleFactor, fit: .custom)
    }

    func nextPage() {
        noteUserNavigation()
        pdfView.goToNextPage(nil)
    }

    func previousPage() {
        noteUserNavigation()
        pdfView.goToPreviousPage(nil)
    }

    func goBack() -> Bool {
        guard pdfView.canGoBack else { return false }
        noteUserNavigation()
        pdfView.goBack(nil)
        return true
    }

    func goForward() -> Bool {
        guard pdfView.canGoForward else { return false }
        noteUserNavigation()
        pdfView.goForward(nil)
        return true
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
        view.window?.makeFirstResponder(pdfView)
    }

    func toggleFind() {
        focusFind()
    }

    func setFindCount(_ text: String) {
        titleStrip.setCount(text)
    }

    private func refreshPaneTitle() {
        let title = session.bookURL.deletingPathExtension().lastPathComponent
        titleStrip.show(title: title, page: "p. \(displayedPageNumber())")
    }

    private func displayedPageNumber() -> Int {
        guard let page = pdfView.currentPage, let document = pdfView.document else { return session.page }
        let index = document.index(for: page)
        guard index != NSNotFound else { return session.page }
        return index + 1
    }

    func search(_ query: String, explicitAdvance: Bool = true) {
        ownsFindSession = true
        (view.window?.windowController as? ReaderWindowController)?.claimFindSession(from: self)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let hasMatches = !matches.isEmpty && matches.first?.string?.localizedCaseInsensitiveContains(trimmed) == true
        let command = FindQuery.command(query: trimmed, previous: lastFindQuery, hasMatches: hasMatches, committed: findCommitted, explicitAdvance: explicitAdvance)
        findBar.stringValue = trimmed
        session.findQuery = trimmed
        switch command {
        case .begin:
            lastFindQuery = trimmed
            findCommitted = false
            startFind(trimmed)
        case .stay:
            findCommitted = true
        case .step:
            stepMatch(forward: true)
        }
    }

    @objc private func foundMatch(_ notification: Notification) {
        guard ownsFind(notification) else { return }
        guard let selection = notification.userInfo?["PDFDocumentFoundSelection"] as? PDFSelection,
              let document = pdfView.document else { return }
        let index = matches.count
        matches.append(selection)
        pendingSearchHits.append(makeSearchHit(selection, index: index, in: document))
        scheduleFindHitsFlush()
    }

    @objc private func findFinished(_ notification: Notification) {
        guard ownsFind(notification) else { return }
        findFlushTimer?.invalidate()
        findFlushTimer = nil
        if pickInitialMatch, let document = pdfView.document {
            let pages = matches.map { pageNumber($0, in: document) }
            matchIndex = FindSelection.index(starts: pages, cursor: max(session.page, 1)) ?? 0
            pickInitialMatch = false
        }
        publishHits()
        showCurrentMatch()
    }

    private func ownsFind(_ notification: Notification) -> Bool {
        guard let document = pdfView.document else { return false }
        return ownsFindSession && (notification.object as? PDFDocument) === document
    }

    private func makeSearchHit(_ selection: PDFSelection, index: Int, in document: PDFDocument) -> SearchHit {
        let page = pageNumber(selection, in: document)
        let copy = selection.copy() as? PDFSelection
        copy?.extendForLineBoundaries()
        let snippet = copy?.string ?? selection.string ?? session.findQuery
        let section = outlineTitle(atPage: page) ?? ""
        return SearchHit(id: index, page: page, snippet: snippet, section: section)
    }

    private func scheduleFindHitsFlush() {
        guard findFlushTimer == nil else { return }
        let timer = Timer(timeInterval: 0.06, repeats: false) { [weak self] _ in
            self?.findFlushTimer = nil
            self?.publishHits()
        }
        RunLoop.main.add(timer, forMode: .common)
        findFlushTimer = timer
    }

    private func publishHits() {
        session.searchHits = pendingSearchHits
        (view.window?.windowController as? ReaderWindowController)?.showFindCount(min(matchIndex + 1, max(matches.count, 1)), of: matches.count)
    }

    private func pageNumber(_ selection: PDFSelection, in document: PDFDocument) -> Int {
        guard let page = selection.pages.first else { return 1 }
        let index = document.index(for: page)
        guard index != NSNotFound, index >= 0, index < document.pageCount else { return 1 }
        return index + 1
    }

    private func showCurrentMatch() {
        guard matches.indices.contains(matchIndex) else { return }
        noteUserNavigation()
        session.searchIndex = matchIndex
        let selection = matches[matchIndex]
        pdfView.setCurrentSelection(selection, animate: true)
        pdfView.scrollSelectionToVisible(nil)
    }

    @objc private func findFromBar() {
        search(findBar.stringValue.isEmpty ? session.findQuery : findBar.stringValue, explicitAdvance: FindCommit.isExplicitAdvance())
    }
    func findNext() { stepMatch(forward: true) }
    func findPrevious() { stepMatch(forward: false) }

    private func startFind(_ query: String) {
        guard let document = pdfView.document else { return }
        findFlushTimer?.invalidate()
        findFlushTimer = nil
        matches = []
        pendingSearchHits = []
        matchIndex = 0
        pickInitialMatch = true
        session.searchHits = []
        if session.sidebar != .searchResults { session.sidebarBeforeSearch = session.sidebar }
        session.sidebar = .searchResults
        document.cancelFindString()
        document.beginFindString(query, withOptions: .caseInsensitive)
    }

    /// Find Next moves one match. A new search must not call this before the first hit is shown.
    private func stepMatch(forward: Bool) {
        let query = findBar.stringValue.isEmpty ? session.findQuery : findBar.stringValue
        session.findQuery = query
        ownsFindSession = true
        (view.window?.windowController as? ReaderWindowController)?.claimFindSession(from: self)
        guard !query.isEmpty else { return }
        if matches.isEmpty || matches.first?.string?.localizedCaseInsensitiveContains(query) != true {
            lastFindQuery = query
            findCommitted = false
            session.findQuery = query
            startFind(query)
            return
        }
        matchIndex = FindSelection.step(count: matches.count, current: matchIndex, forward: forward)
        session.searchIndex = matchIndex
        (view.window?.windowController as? ReaderWindowController)?.showFindCount(matchIndex + 1, of: matches.count)
        showCurrentMatch()
    }

    var hasActiveSelection: Bool {
        pdfView.currentSelection?.string?.contains { !$0.isWhitespace } ?? false
    }

    func captureSelection(showBar: Bool = true) {
        guard let selection = pdfView.currentSelection, let text = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            session.selection = nil
            return
        }
        let page = selection.pages.first
        let pageNumber = page.flatMap { pdfView.document?.index(for: $0) }.map { $0 + 1 }
        let pageText = page?.string ?? ""
        let span = SentenceSpan.sentence(containing: text, in: pageText)
        var rects: [[Double]] = []
        if let page {
            for line in selection.selectionsByLine() {
                let bounds = line.bounds(for: page)
                rects.append([bounds.minX, bounds.minY, bounds.maxX, bounds.maxY])
            }
        }
        session.selection = SelectionContext(
            text: text,
            page: pageNumber,
            section: session.sectionTitle,
            prefix: span?.prefix ?? "",
            suffix: span?.suffix ?? "",
            sentence: span?.sentence ?? text,
            rects: rects,
            ttsStart: ttsPosition(of: selection)
        )
        if showBar, session.settings.showSelectionBar, let union = selectionBounds(of: pdfView.currentSelection) {
            (view.window?.windowController as? ReaderWindowController)?.showSelectionBar(relativeTo: union, in: pdfView)
        }
    }

    private func selectionBounds(of selection: PDFSelection?) -> NSRect? {
        guard let selection else { return nil }
        var union: NSRect?
        for line in selection.selectionsByLine() {
            guard let page = line.pages.first else { continue }
            let converted = pdfView.convert(line.bounds(for: page), from: page)
            guard converted.width > 0, converted.height > 0 else { continue }
            union = union.map { $0.union(converted) } ?? converted
        }
        return union
    }

    func refreshAnnotations() {
        applyDisplayedRotations()
        // A rotated page moves its text without scrolling.
        ttsOverlay.needsDisplay = true
        for annotation in annotations {
            annotation.page?.removeAnnotation(annotation)
        }
        annotations.removeAll()
        highlightIDs.removeAll()
        guard let document = pdfView.document else { return }
        let dark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        for highlight in session.highlights {
            guard let pageNumber = highlight.page, let page = document.page(at: pageNumber - 1) else { continue }
            let rects = highlight.rects.isEmpty ? rectsFor(quote: highlight.quote, on: page) : highlight.rects
            for rect in rects {
                let bounds = NSRect(x: rect[0], y: rect.count > 1 ? rect[1] : 0, width: max((rect.count > 2 ? rect[2] : rect[0]) - rect[0], 4), height: max((rect.count > 3 ? rect[3] : rect[1]) - (rect.count > 1 ? rect[1] : 0), 4))
                let annotation = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
                if let parts = HighlightAppearance.components(color: highlight.color, dark: dark) {
                    annotation.color = NSColor(calibratedRed: parts.r, green: parts.g, blue: parts.b, alpha: parts.a)
                } else {
                    annotation.color = ReaderColor.nsColor(highlight.color).withAlphaComponent(HighlightAppearance.opacity)
                }
                page.addAnnotation(annotation)
                annotations.append(annotation)
                highlightIDs[ObjectIdentifier(annotation)] = highlight.id
            }
        }
        overlay.needsLayout = true
        ReaderSignals.emit(
            ReaderSignals.annotationsPainted,
            object: self,
            document: session.bookURL.path,
            info: [
                "kind": "pdf",
                "highlights": "\(session.highlights.count)",
                "notes": "\(session.notes.count)",
            ]
        )
    }

    func unlockPDF(password: String) -> Bool {
        let sessionOK = session.unlockPDF(password: password)
        if let doc = pdfView.document, doc.isLocked {
            _ = doc.unlock(withPassword: password)
        }
        applyDisplayedRotations()
        refreshAnnotations()
        scheduleFirstDrawnCheckIfNeeded()
        return sessionOK
    }

    private func applyDisplayedRotations() {
        guard let document = pdfView.document else { return }
        for (key, rotation) in session.package.state.rotations {
            guard let number = Int(key), let page = document.page(at: number - 1) else { continue }
            if page.rotation != rotation { page.rotation = rotation }
        }
    }

    /// Prefer the 1-based page stored on the mark, not PDFKit's 0-based index or
    /// the left page of a two-page spread, so the window subtitle stays correct.
    private func pinPageFromMark(_ position: ReadingPosition) {
        guard let page = position.page else { return }
        let number = max(page, 1)
        pinnedRevealPage = number
        if publishesPosition {
            let count = pdfView.document?.pageCount ?? session.pageCount
            session.updatePage(number, count: max(count, 1), section: position.section ?? session.sectionTitle)
        }
        refreshPaneTitle()
        // Hold through PDFKit's follow-up pageChanged, then allow normal updates.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.pinnedRevealPage == number {
                if self.publishesPosition {
                    let count = self.pdfView.document?.pageCount ?? self.session.pageCount
                    self.session.updatePage(number, count: max(count, 1), section: position.section ?? self.session.sectionTitle)
                    self.refreshPaneTitle()
                }
                self.pinnedRevealPage = nil
            }
        }
    }

    func reveal(_ position: ReadingPosition) {
        guard let document = pdfView.document else { return }
        let index = min(max((position.page ?? 1) - 1, 0), max(document.pageCount - 1, 0))
        guard let page = document.page(at: index) else { return }
        noteUserNavigation()
        if let zoom = position.zoom {
            pdfView.autoScales = false
            pdfView.scaleFactor = zoom
        }
        let bounds = page.bounds(for: pdfView.displayBox)
        let y = position.pdfY ?? (bounds.maxY - (position.scrollY ?? 0) * bounds.height)
        // A destination puts this point at the top of the view. go(to:rect:) leaves
        // the page where it is when that corner is already barely on screen.
        let destination = PDFDestination(page: page, at: NSPoint(x: position.pdfX ?? bounds.minX, y: y))
        pdfView.go(to: destination)
        if position.pdfY == nil, position.scrollY == nil, let quote = position.quote?.trimmingCharacters(in: .whitespacesAndNewlines), !quote.isEmpty, let pageText = page.string {
            if let range = pageText.range(of: quote, options: [.caseInsensitive, .diacriticInsensitive]),
               let selection = page.selection(for: NSRange(range, in: pageText)) {
                pdfView.go(to: selection)
                flashRect(selection.bounds(for: page), on: page)
            }
        }
        pinPageFromMark(position)
    }

    /// Scrolls this pane only and flashes the quote for about a second.
    func showInPane(_ position: ReadingPosition) {
        reveal(position)
        guard let document = pdfView.document, let pageNumber = position.page, let page = document.page(at: pageNumber - 1) else { return }
        guard let quote = position.quote, let string = page.string, let range = string.range(of: quote), let selection = page.selection(for: NSRange(range, in: string)) else { return }
        pdfView.setCurrentSelection(selection, animate: true)
        let flash = PDFAnnotation(bounds: selection.bounds(for: page), forType: .highlight, withProperties: nil)
        flash.color = NSColor.systemYellow.withAlphaComponent(0.55)
        page.addAnnotation(flash)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            page.removeAnnotation(flash)
        }
    }

    var noteHostView: NSView { pdfView }

    func noteRect(for id: String) -> NSRect? {
        guard let item = session.annotation(matching: id),
              let pageNumber = item.page,
              let page = pdfView.document?.page(at: pageNumber - 1) else { return nil }
        // The stored line rects name this occurrence exactly; a text search finds only the first.
        let stored = item.rects.filter { $0.count >= 4 }
        if !stored.isEmpty {
            let union = stored.dropFirst().reduce(Self.pageRect(stored[0])) { $0.union(Self.pageRect($1)) }
            return pdfView.convert(union, from: page)
        }
        if let string = page.string, let range = string.range(of: item.quote), let selection = page.selection(for: NSRange(range, in: string)) {
            return pdfView.convert(selection.bounds(for: page), from: page)
        }
        return pdfView.convert(page.bounds(for: pdfView.displayBox), from: page)
    }

    /// A stored rect is `[minX, minY, maxX, maxY]` in page space.
    private static func pageRect(_ rect: [Double]) -> NSRect {
        NSRect(x: rect[0], y: rect[1], width: rect[2] - rect[0], height: rect[3] - rect[1])
    }

    func consumePendingJump() {
        guard session.pendingReaderLink != nil, !applyingJump else { return }
        guard view.window != nil, pdfView.bounds.width > 160, pdfView.document != nil else { return }
        // The opening fit ends in `restorePositionOnce`. Applying the link earlier
        // lets that fit put the saved page back on screen.
        if !didRestorePosition { return }
        applyPendingLinkNow()
    }

    private func applyPendingLinkNow() {
        guard !applyingJump, let link = session.pendingReaderLink else { return }
        guard let jump = PDFJumpResolver.resolve(link: link, highlights: session.highlights, notes: session.notes) else {
            session.pendingReaderLink = nil
            return
        }
        session.pendingReaderLink = nil
        if !didFinishOpeningLayout {
            stickJump = jump
        }
        showJump(jump, flash: true)
    }

    private func showJump(_ jump: PDFJump, flash: Bool) {
        guard !applyingJump, let document = pdfView.document else { return }
        let index = min(max(jump.page - 1, 0), max(document.pageCount - 1, 0))
        guard let page = document.page(at: index) else { return }
        applyingJump = true
        defer { applyingJump = false }
        noteUserNavigation()
        if let rect = unionRect(jump.rects) {
            pdfView.go(to: rect, on: page)
            if flash { flashRect(rect, on: page) }
        } else if let quote = jump.quote, let string = page.string, let range = string.range(of: quote), let selection = page.selection(for: NSRange(range, in: string)) {
            pdfView.go(to: selection)
            pdfView.setCurrentSelection(selection, animate: false)
            if flash { flashRect(selection.bounds(for: page), on: page) }
        } else {
            reveal(ReadingPosition(page: document.index(for: page) + 1, scrollY: jump.scrollY, pdfY: jump.pdfY))
        }
        let number = document.index(for: page) + 1
        session.updatePage(number, count: document.pageCount, section: outlineTitle(atPage: number))
        if didFinishOpeningLayout {
            stickJump = nil
        }
    }

    private func unionRect(_ rects: [[Double]]) -> NSRect? {
        var result: NSRect?
        for rect in rects where rect.count >= 4 {
            let width = rect[2] - rect[0]
            let height = rect[3] - rect[1]
            guard width > 0.5, height > 0.5 else { continue }
            let next = NSRect(x: rect[0], y: rect[1], width: width, height: height)
            result = result.map { $0.union(next) } ?? next
        }
        return result
    }

    private func flashRect(_ rect: NSRect, on page: PDFPage) {
        let flash = PDFAnnotation(bounds: rect, forType: .highlight, withProperties: nil)
        flash.color = NSColor.systemYellow.withAlphaComponent(0.55)
        page.addAnnotation(flash)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            page.removeAnnotation(flash)
        }
    }

    func currentPosition() -> ReadingPosition {
        guard let page = pdfView.currentPage, let document = pdfView.document else {
            return ReadingPosition(page: session.page, zoom: pdfView.scaleFactor)
        }
        let number = document.index(for: page) + 1
        let pageBounds = page.bounds(for: pdfView.displayBox)
        let visible = pdfView.convert(pdfView.bounds, to: page)
        let fromTop = pageBounds.maxY - visible.maxY
        let scroll = pageBounds.height > 0 ? min(max(fromTop / pageBounds.height, 0), 1) : 0
        return ReadingPosition(
            page: number,
            scrollY: scroll,
            zoom: pdfView.scaleFactor,
            pdfX: visible.minX,
            pdfY: visible.maxY,
            section: session.sectionTitle,
            quote: session.selection?.text
        )
    }

    @discardableResult
    func dismissLookupIfShown() -> Bool {
        lookupPopover.dismissIfShown(session: session)
    }

    func showLookup() {
        var anchorRect: NSRect?
        if let sel = pdfView.currentSelection, let page = sel.pages.first ?? pdfView.currentPage {
            anchorRect = pdfView.convert(sel.bounds(for: page), from: page)
        }
        lookupPopover.show(session: session, relativeTo: anchorRect, of: pdfView) { [weak self] in
            self?.refreshAnnotations()
        }
    }

    @objc private func pageChanged() {
        // Every pane repaints, including one that does not publish its position.
        ttsOverlay.needsDisplay = true
        overlay.needsLayout = true
        refreshPaneTitle()
        // A page turn the voice did not make detaches follow-text, even if nothing scrolled.
        reportUserScrollIfNeeded()
        guard publishesPosition else { return }
        // A mark or vault-link restore is still waiting; keep the 1-based page
        // already written onto the session so the subtitle does not flash the
        // document's initial page.
        if session.pendingMarkReveal != nil { return }
        guard let page = pdfView.currentPage, let document = pdfView.document else { return }
        let index = document.index(for: page)
        guard index != NSNotFound else { return }
        let number = index + 1
        if let pinned = pinnedRevealPage {
            if number == pinned {
                pinnedRevealPage = nil
            } else {
                // PDFKit often reports the left page of a spread, or a neighbor
                // still on screen after go(to:). Hold the 1-based mark page.
                session.updatePage(pinned, count: document.pageCount, section: session.sectionTitle)
                refreshPaneTitle()
                return
            }
        }
        session.updatePage(number, count: document.pageCount, section: outlineTitle(atPage: number))
        session.rememberScroll(currentPosition())
        overlay.needsLayout = true
    }

    @objc private func scrolled() {
        if publishesPosition { session.rememberScroll(currentPosition()) }
        overlay.needsLayout = true
        (view.window?.windowController as? ReaderWindowController)?.dismissSelectionBar()
        ttsOverlay.needsDisplay = true
        reportUserScrollIfNeeded()
    }

    /// Trackpad and wheel gestures are always the user's, even inside the bridge's own scroll window.
    @objc private func userBeganScrolling() {
        cancelTTSScrollAnimation()
        reportUserScrollIfNeeded(always: true)
    }

    @objc private func scaleChanged() {
        ttsOverlay.needsDisplay = true
        if ttsSessionActive { beginTTSProgrammaticScroll(0.4) }
        guard !suppressScaleSave else { return }
        guard pdfView.bounds.width > 160, pdfView.bounds.height > 160 else { return }
        overlay.needsLayout = true
        let scale = pdfView.scaleFactor
        guard scale.isFinite, scale > 0.05 else { return }
        if pdfView.autoScales {
            storeZoom(scale, fit: .fitPage)
        } else if (lockedFit ?? session.fitMode) == .fitWidth {
            storeZoom(scale, fit: .fitWidth)
        } else if abs(scale - 1) < 0.001 && (lockedFit ?? session.fitMode) == .actual {
            storeZoom(1, fit: .actual)
        } else {
            storeZoom(scale, fit: .custom)
        }
    }

    private func highlightID(atViewPoint point: NSPoint) -> String? {
        guard let page = pdfView.page(for: point, nearest: true) else { return nil }
        let pagePoint = pdfView.convert(point, to: page)
        for annotation in page.annotations where annotation.bounds.contains(pagePoint) {
            if let id = highlightIDs[ObjectIdentifier(annotation)] { return id }
        }
        return nil
    }

    func enclosingScrollClip(in view: NSView) -> NSClipView? {
        if let scroll = view as? NSScrollView { return scroll.contentView }
        for subview in view.subviews {
            if let found = enclosingScrollClip(in: subview) { return found }
        }
        return nil
    }

    private func rectsFor(quote: String, on page: PDFPage) -> [[Double]] {
        guard !quote.isEmpty, let string = page.string, let range = string.range(of: quote) else { return [] }
        let nsRange = NSRange(range, in: string)
        guard let selection = page.selection(for: nsRange) else { return [] }
        return selection.selectionsByLine().map { line in
            let bounds = line.bounds(for: page)
            return [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY]
        }
    }
}

final class ReaderPDFView: PDFView {
    weak var session: ReaderSession? {
        didSet { highlightMenu.session = session }
    }
    var onMouseUp: (() -> Void)?
    var highlightIDAt: ((NSPoint) -> String?)?
    private static let clickSlop: CGFloat = 4
    private var mouseDownPoint: NSPoint?
    private let highlightMenu = HighlightContextMenuBuilder()
    var onOpenHighlight: ((String, Bool) -> Void)?
    var prepareSelection: (() -> Void)?
    /// "Read Aloud from Here", with the clicked point in view coordinates.
    var onReadAloud: ((NSPoint) -> Void)?
    var beginFind: (() -> Void)?
    var onPageDrawn: (() -> Void)?
    /// While Read Aloud is open on this pane, a plain click seeks instead of selecting.
    var isTTSActive: (() -> Bool)?
    var onTTSMouseDown: (() -> Void)?
    var onTTSClickSeek: ((NSPoint) -> Void)?
    var containsSelectionAt: ((NSPoint) -> Bool)?
    private static let ttsClickSlop: CGFloat = 6
    /// Recorded on mouse down, because following a link changes what is under the pointer.
    private var pressedOnLink = false

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        mouseDownPoint = point
        pressedOnLink = areaOfInterest(for: point).contains(.linkArea)
        if isTTSActive?() == true {
            // First, so the page cannot scroll underneath the pointer.
            onTTSMouseDown?()
            // PDFKit would extend a retained selection anchor into a whole passage.
            let modifiers = event.modifierFlags.intersection([.shift, .command, .option, .control])
            if event.clickCount == 1, modifiers.isEmpty || modifiers == .shift { clearSelection() }
        }
        super.mouseDown(with: event)
        // PDFKit on macOS 15+ tracks drags/clicks modally inside super.mouseDown and consumes
        // leftMouseUp without calling mouseUp(with:). Finish the gesture here when that happened.
        if mouseDownPoint != nil,
           let ending = window?.currentEvent ?? NSApp.currentEvent,
           ending.type == .leftMouseUp {
            finishPrimaryMouseRelease(with: ending)
        }
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        finishPrimaryMouseRelease(with: event)
    }

    private func finishPrimaryMouseRelease(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        mouseDownPoint = nil
        let point = convert(event.locationInWindow, from: nil)
        let listening = isTTSActive?() == true
        // A drag that selected text is a selection, even when it began or ended on a highlight.
        let slop = listening ? Self.ttsClickSlop : Self.clickSlop
        let dragged = hypot(point.x - start.x, point.y - start.y) > slop
        if listening, !dragged, !pressedOnLink, event.clickCount == 1 {
            clearSelection()
            session?.selection = nil
            onTTSClickSeek?(point)
            return
        }
        let selecting = !(currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if !dragged, !selecting, let id = highlightIDAt?(point) {
            onOpenHighlight?(id, event.modifierFlags.contains(.option))
            return
        }
        onMouseUp?()
    }

    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let id = highlightIDAt?(point) {
            NSMenu.popUpContextMenu(highlightMenu.menu(for: id), with: event, for: self)
            return
        }
        super.rightMouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let point = convert(event.locationInWindow, from: nil)
        if highlightIDAt?(point) != nil { return nil }
        // A selection somewhere else on screen does not belong to this click.
        let onSelection = containsSelectionAt?(point) == true
        if onSelection { prepareSelection?() }
        guard onSelection, let session, let text = session.selection?.text, !text.isEmpty else {
            // No selection here: read from the word under the pointer.
            let base = super.menu(for: event) ?? NSMenu()
            if !base.items.isEmpty { base.addItem(.separator()) }
            base.addItem(readAloudItem(at: point))
            return base
        }
        for title in ["Highlight", "Note", "Look Up", "Ask AI", "Read Aloud from Here", "Copy"] {
            let item = title == "Read Aloud from Here"
                ? readAloudItem(at: point)
                : NSMenuItem(title: title, action: #selector(selectionMenu(_:)), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        let word = text.split(separator: " ").first.map(String.init) ?? text
        let lookup = NSMenuItem(title: "Look Up “\(word)”", action: #selector(selectionMenu(_:)), keyEquivalent: "")
        lookup.target = self
        menu.addItem(lookup)
        let link = NSMenuItem(title: "Copy Link to Selection", action: #selector(selectionMenu(_:)), keyEquivalent: "")
        link.target = self
        menu.addItem(link)
        let search = NSMenuItem(title: "Search for “\(text.prefix(40))”", action: #selector(selectionMenu(_:)), keyEquivalent: "")
        search.target = self
        menu.addItem(search)
        return menu
    }

    private func readAloudItem(at point: NSPoint) -> NSMenuItem {
        let item = NSMenuItem(title: "Read Aloud from Here", action: #selector(readAloudFromPoint(_:)), keyEquivalent: "r")
        item.keyEquivalentModifierMask = [.command, .option]
        item.representedObject = NSValue(point: point)
        item.target = self
        return item
    }

    @objc private func readAloudFromPoint(_ sender: NSMenuItem) {
        guard let point = (sender.representedObject as? NSValue)?.pointValue else { return }
        onReadAloud?(point)
    }

    @objc private func selectionMenu(_ sender: NSMenuItem) {
        guard let session else { return }
        let title = sender.title
        if title == "Highlight" { session.highlight(color: session.package.state.lastHighlightColor) }
        else if title == "Note" { session.addNote() }
        else if title.hasPrefix("Look Up") { session.lookUp() }
        else if title == "Ask AI" { session.show(tab: .askAI) }
        else if title == "Copy" {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(session.selection?.text ?? "", forType: .string)
        } else if title == "Copy Link to Selection" {
            let link = CopyLink.make(path: session.bookURL.path, page: session.selection?.page, cfi: session.selection?.cfi, quote: session.selection?.text ?? "")
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(link.url, forType: .string)
        } else if title.hasPrefix("Search") {
            session.findQuery = session.selection?.text ?? ""
            beginFind?()
        }
    }

    override func draw(_ page: PDFPage, to context: CGContext) {
        super.draw(page, to: context)
        if onPageDrawn != nil {
            DispatchQueue.main.async { [weak self] in
                self?.onPageDrawn?()
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if document != nil, !visiblePages.isEmpty {
            onPageDrawn?()
        }
    }
}

final class NoteOverlay: NSView {
    weak var pdfView: PDFView?
    weak var session: ReaderSession?
    private var glyphs: [String: NSImageView] = [:]
    private static let glyphSide: CGFloat = 20
    private var cards: [String: NSTextField] = [:]

    override var tag: Int { 77 }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    override func layout() {
        super.layout()
        guard let pdfView, let session, let document = pdfView.document else { return }
        let notes = session.annotations.filter(\.hasNote)
        let live = Set(notes.map(\.id))
        for (id, view) in glyphs where !live.contains(id) { view.removeFromSuperview(); glyphs[id] = nil }
        for (id, view) in cards where !live.contains(id) { view.removeFromSuperview(); cards[id] = nil }
        let visible = Set(pdfView.visiblePages.map { document.index(for: $0) + 1 })
        var cardSlots: [(id: String, y: Double)] = []
        var glyphSlots: [(id: String, y: Double)] = []
        var glyphX: [String: CGFloat] = [:]
        var cardWidths: [String: CGFloat] = [:]
        var cardX: [String: CGFloat] = [:]
        for item in notes {
            guard let pageNumber = item.page, visible.contains(pageNumber), let page = document.page(at: pageNumber - 1) else { continue }
            let passage = rect(for: item, on: page, pdfView: pdfView) ?? pdfView.convert(page.bounds(for: pdfView.displayBox), from: page)
            let pageRect = pdfView.convert(page.bounds(for: pdfView.displayBox), from: page)
            let margin = bounds.maxX - pageRect.maxX
            let showCard = session.showMarginNotes && margin >= 180
            let glyph = glyphs[item.id] ?? makeGlyph(item)
            glyphs[item.id] = glyph
            // A recolor reuses the glyph, so its tint follows the highlight.
            style(glyph, color: item.color)
            if margin < 18 {
                let pageBounds = page.bounds(for: pdfView.displayBox)
                let marker = NSRect(x: pageBounds.maxX - 16, y: pageBounds.midY, width: 14, height: 14)
                glyphX[item.id] = pdfView.convert(marker, from: page).minX
            } else {
                glyphX[item.id] = min(pageRect.maxX + 4, bounds.maxX - Self.glyphSide - 4)
            }
            glyphSlots.append((id: item.id, y: Double(passage.maxY - Self.glyphSide)))
            glyph.toolTip = item.body.split(whereSeparator: \.isNewline).first.map(String.init) ?? item.quote
            if showCard {
                let card = cards[item.id] ?? makeCard(item)
                cards[item.id] = card
                card.stringValue = item.body
                card.backgroundColor = ReaderColor.nsColor(item.color).withAlphaComponent(0.16)
                cardSlots.append((id: item.id, y: Double(passage.maxY - 54)))
                cardX[item.id] = pageRect.maxX + 22
                cardWidths[item.id] = min(margin - 28, 220)
            } else {
                cards[item.id]?.removeFromSuperview()
                cards[item.id] = nil
            }
        }
        // Two notes on one line stack instead of covering each other.
        for placed in MarginLayout.stack(glyphSlots, height: Double(Self.glyphSide), gap: 2) {
            glyphs[placed.id]?.frame = NSRect(x: glyphX[placed.id] ?? 0, y: placed.y, width: Self.glyphSide, height: Self.glyphSide)
        }
        for placed in MarginLayout.stack(cardSlots, height: 54) {
            guard let card = cards[placed.id] else { continue }
            card.frame = NSRect(x: cardX[placed.id] ?? 0, y: placed.y, width: cardWidths[placed.id] ?? 180, height: 54)
        }
    }

    private func makeGlyph(_ item: Annotation) -> NSImageView {
        let image = NSImageView()
        image.image = NSImage(systemSymbolName: "text.bubble.fill", accessibilityDescription: "Note")
        image.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        image.imageScaling = .scaleNone
        image.imageAlignment = .alignCenter
        image.wantsLayer = true
        image.layer?.cornerRadius = Self.glyphSide / 2
        image.layer?.borderWidth = 1
        image.identifier = NSUserInterfaceItemIdentifier(item.id)
        image.setAccessibilityRole(.button)
        image.setAccessibilityLabel("Open note")
        let click = NSClickGestureRecognizer(target: self, action: #selector(open(_:)))
        image.addGestureRecognizer(click)
        addSubview(image)
        return image
    }

    private func style(_ glyph: NSImageView, color: Int) {
        let tint = ReaderColor.nsColor(color)
        glyph.contentTintColor = tint
        glyph.layer?.backgroundColor = tint.withAlphaComponent(0.18).cgColor
        glyph.layer?.borderColor = tint.withAlphaComponent(0.45).cgColor
    }

    private func makeCard(_ item: Annotation) -> NSTextField {
        let field = NSTextField(labelWithString: item.body)
        field.font = .systemFont(ofSize: 11)
        field.maximumNumberOfLines = 3
        field.lineBreakMode = .byTruncatingTail
        field.textColor = .labelColor
        field.drawsBackground = true
        field.isBordered = false
        field.identifier = NSUserInterfaceItemIdentifier(item.id)
        let click = NSClickGestureRecognizer(target: self, action: #selector(openCard(_:)))
        field.addGestureRecognizer(click)
        addSubview(field)
        return field
    }

    private func rect(for item: Annotation, on page: PDFPage, pdfView: PDFView) -> NSRect? {
        if let stored = item.rects.first, stored.count >= 4 {
            let bounds = NSRect(x: stored[0], y: stored[1], width: stored[2] - stored[0], height: stored[3] - stored[1])
            return pdfView.convert(bounds, from: page)
        }
        guard let string = page.string, let range = string.range(of: item.quote), let selection = page.selection(for: NSRange(range, in: string)) else { return nil }
        return pdfView.convert(selection.bounds(for: page), from: page)
    }

    @objc private func openCard(_ sender: NSClickGestureRecognizer) {
        guard let id = (sender.view as? NSTextField)?.identifier?.rawValue else { return }
        session?.lastAnnotationHit = id
        session?.openAnnotation(id)
    }

    @objc private func open(_ sender: NSClickGestureRecognizer) {
        guard let id = (sender.view as? NSImageView)?.identifier?.rawValue else { return }
        let option = NSEvent.modifierFlags.contains(.option) || NSApp.currentEvent?.modifierFlags.contains(.option) == true
        if option {
            (window?.windowController as? ReaderWindowController)?.openInPane(id: id)
            return
        }
        session?.lastAnnotationHit = id
        session?.openAnnotation(id)
    }
}
