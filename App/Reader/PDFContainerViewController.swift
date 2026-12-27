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
    var lockedFit: FitMode?
    var lockedZoom: Double?
    let pdfView = ReaderPDFView()
    let marginRail = MarginRailView()
    let overlay = NoteOverlay()
    weak var noteEditor: NotePopoverController?
    private let titleStrip = PaneTitleStrip()
    private var findBar: NSSearchField { titleStrip.findField }
    private var stripTop: NSLayoutConstraint?
    private var pdfTrailing: NSLayoutConstraint?
    var lastMarginNotesEnabled = false
    let ttsOverlay = PDFTTSOverlay()
    let helpOverlay = PDFHelpOverlay()
    var help: PDFHelp?
    /// Extra room to the right of the page while a help card sits there.
    var helpGutter: CGFloat = 0
    /// The passage the page moved for, so that closing help can put it back where it was.
    var helpSpot: (page: PDFPage, point: NSPoint)?
    var onManualScrollDuringTTS: (() -> Void)?
    /// The player is open, so scrolls the user makes detach follow-text.
    var ttsSessionActive = false
    var ttsProgrammaticUntil = Date.distantPast
    var ttsRelayoutUntil = Date.distantPast
    var ttsLaidOutSize = CGSize.zero
    /// True only while the bridge is inside its own synchronous scroll call.
    var isProgrammaticScrolling = false
    /// Kept so a rebuilt scroll view gets the player's padding back.
    var ttsBottomInset: CGFloat = 0 {
        didSet {
            noteEditor?.updateViewport(bottomInset: ttsBottomInset)
            reportHelpPlace()
        }
    }
    var ttsSentenceCache: (pageIndex: Int, range: NSRange, rects: [NSRect])?
    var ttsFollowPlanner = TTSFollowPlanner()
    var ttsScrollSpring = TTSScrollSpring()
    var ttsScrollLastTick: CFTimeInterval = 0
    var ttsScrollExpectedY: CGFloat = 0
    var ttsScrollTimer: Timer?
    private weak var observedClip: NSClipView?
    private var observesScrolling = false
    var findController: PDFFindController?
    var contactHost: NSHostingController<ContactSheetView>?
    var annotations: [PDFAnnotation] = []
    var highlightIDs: [ObjectIdentifier: String] = [:]
    /// Pages whose notes and kept words already have their yellow line.
    var underlinedPages = Set<Int>()
    var passageLines: [String: [NSRect]] = [:]

    var didRestorePosition = false
    var didFinishOpeningLayout = false
    var didEmitFirstDrawn = false
    var applyingJump = false
    var stickJump: PDFJump?
    /// Saved or synced position kept through opening layout passes until the final scale is settled.
    var pendingOpeningRestore: ReadingPosition?
    /// 1-based page from a mark/link reveal. Kept until PDFKit reports that page
    /// so a closed-book jump to body page 3 cannot show "Page 2" in the subtitle.
    var pinnedRevealPage: Int?
    private var suppressScaleSave = false
    private var lastFitSize: CGSize = .zero

    init(session: ReaderSession) {
        self.session = session
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        view = MarginContainerView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        lastMarginNotesEnabled = wantsMarginNotes
        pdfView.translatesAutoresizingMaskIntoConstraints = false
        pdfView.autoScales = false
        pdfView.displayDirection = .vertical
        pdfView.displaysPageBreaks = true
        pdfView.displayBox = .mediaBox
        pdfView.backgroundColor = .windowBackgroundColor
        pdfView.setAccessibilityIdentifier(AccessibilityID.readerSurface)
        pdfView.setAccessibilityLabel("Document content")
        // Each pane owns a document. A shared PDFDocument only redraws annotations in one PDFView.
        let doc = PDFDocument(data: session.bookData) ?? session.pdfDocument
        if let password = session.pdfPassword, doc?.isLocked == true {
            _ = doc?.unlock(withPassword: password)
        }
        pdfView.document = doc
        // Set scale bounds after assigning `document` so PDFKit does not reset
        // the inner scroll view's maxMagnification back to 100.
        pdfView.minScaleFactor = 0.1
        pdfView.maxScaleFactor = 8
        applyDisplayedRotations()
        view.addSubview(pdfView)
        // Below the note overlay so glyphs and cards stay on top of the spoken sentence.
        ttsOverlay.pdfView = pdfView
        ttsOverlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(ttsOverlay)
        helpOverlay.pdfView = pdfView
        helpOverlay.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(helpOverlay)
        marginRail.pdfView = pdfView
        marginRail.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(marginRail)
        overlay.pdfView = pdfView
        overlay.session = session
        overlay.railView = marginRail
        overlay.onLayout = { [weak self] in
            guard let self else { return }
            self.underlineVisiblePages()
            self.reportHelpPlace()
            guard let noteEditor = self.noteEditor,
                  let id = noteEditor.activeID(in: self.pdfView) else { return }
            noteEditor.updateAnchor(self.noteRect(for: id), in: self.pdfView, bottomInset: self.ttsBottomInset)
        }
        overlay.linesOf = { [weak self] item, page in self?.lines(of: item, on: page) ?? [] }
        overlay.onHoverEcho = { [weak self] page, lines in self?.helpOverlay.wash = lines.map { (page, $0) } }
        overlay.onPeekEcho = { [weak self] echo, mark in
            guard let self, let window = self.view.window?.windowController as? ReaderWindowController else { return }
            window.peek(echo.note, in: self, relativeTo: mark.bounds, of: mark)
        }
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
        let trailingConstraint = pdfView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        pdfTrailing = trailingConstraint
        NSLayoutConstraint.activate([
            titleStrip.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            titleStrip.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stripConstraint,
            pdfView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            trailingConstraint,
            pdfView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            pdfView.topAnchor.constraint(equalTo: titleStrip.bottomAnchor),
            ttsOverlay.leadingAnchor.constraint(equalTo: pdfView.leadingAnchor),
            ttsOverlay.trailingAnchor.constraint(equalTo: pdfView.trailingAnchor),
            ttsOverlay.topAnchor.constraint(equalTo: pdfView.topAnchor),
            ttsOverlay.bottomAnchor.constraint(equalTo: pdfView.bottomAnchor),
            helpOverlay.leadingAnchor.constraint(equalTo: pdfView.leadingAnchor),
            helpOverlay.trailingAnchor.constraint(equalTo: pdfView.trailingAnchor),
            helpOverlay.topAnchor.constraint(equalTo: pdfView.topAnchor),
            helpOverlay.bottomAnchor.constraint(equalTo: pdfView.bottomAnchor),
            marginRail.leadingAnchor.constraint(equalTo: pdfView.trailingAnchor),
            marginRail.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            marginRail.topAnchor.constraint(equalTo: pdfView.topAnchor),
            marginRail.bottomAnchor.constraint(equalTo: pdfView.bottomAnchor),
            overlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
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
        let finder = PDFFindController(
            session: session,
            pdfView: pdfView,
            findBar: findBar,
            isSessionOwner: { [weak self] in self?.ownsFindSession ?? false },
            onClaimSession: { [weak self] in
                guard let self else { return }
                self.ownsFindSession = true
                (self.view.window?.windowController as? ReaderWindowController)?.claimFindSession(from: self)
            },
            onShowFindCount: { [weak self] index, total in
                (self?.view.window?.windowController as? ReaderWindowController)?.showFindCount(index, of: total)
            },
            onShowMatch: { [weak self] in self?.noteUserNavigation() }
        )
        finder.observeDocument(pdfView.document)
        findController = finder
        applyDisplayMode()
        // Do not scale here. bounds are still zero, and PDFView would stick at minScaleFactor (10%).
        NotificationCenter.default.addObserver(self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: pdfView)
        NotificationCenter.default.addObserver(self, selector: #selector(scaleChanged), name: .PDFViewScaleChanged, object: pdfView)
        pdfView.onMouseUp = { [weak self] in self?.captureSelection() }
        pdfView.highlightIDAt = { [weak self] point in self?.highlightID(atViewPoint: point) }
        var origin: ReadingPosition?
        pdfView.onLinkPressed = { [weak self] in origin = self?.currentPosition() }
        pdfView.onLinkFollowed = { [weak self] in
            // PDFKit moves on the next turn of the run loop.
            DispatchQueue.main.async { [weak self] in
                guard let self, let from = origin else { return }
                origin = nil
                let now = self.currentPosition()
                if now.page != from.page || abs((now.scrollY ?? 0) - (from.scrollY ?? 0)) > 0.01 { self.session.recordJump(from: from, to: now) }
            }
        }
        pdfView.onClickWordAt = { [weak self] point in
            guard let self, let hit = self.keptWord(atViewPoint: point),
                  let window = self.view.window?.windowController as? ReaderWindowController else { return false }
            window.peek(hit.note, in: self, relativeTo: hit.rect, of: self.pdfView, atLine: true)
            return true
        }
        pdfView.onOpenHighlight = { [weak self] id, option in
            guard let self else { return }
            if option {
                (self.view.window?.windowController as? ReaderWindowController)?.openInPane(id: id)
                return
            }
            self.session.lastAnnotationHit = id
            if self.noteEditor?.toggleOff(id: id, in: self.pdfView) == true { return }
            self.session.openAnnotation(id)
        }
        pdfView.onClickImageAt = { [weak self] point in
            self?.openImageIfPresent(atViewPoint: point) ?? false
        }
        pdfView.session = session
        pdfView.prepareSelection = { [weak self] in self?.captureSelection(showBar: false) }
        pdfView.onReadAloud = { [weak self] point in self?.readAloud(at: point) }
        pdfView.isTTSActive = { [weak self] in self?.ttsSessionActive ?? false }
        pdfView.onTTSMouseDown = { [weak self] in
            self?.cancelTTSScrollAnimation()
            self?.closeHelp()
        }
        pdfView.onTTSClickSeek = { [weak self] point in
            self?.closeHelp()
            // A click on blank paper must not restart from the top of the view.
            self?.readAloud(at: point, fallingBackToViewport: false)
        }
        pdfView.containsSelectionAt = { [weak self] point in self?.selectionContains(point) ?? false }
        NotificationCenter.default.addObserver(self, selector: #selector(visiblePagesChanged), name: .PDFViewVisiblePagesChanged, object: pdfView)
        pdfView.beginFind = { [weak self] in self?.toggleFind() }
        pdfView.onPageDrawn = { [weak self] in self?.handlePageDrawn() }
        session.watchAnnotations(self) { [weak self] in
            self?.refreshAnnotations()
        }
        refreshAnnotations()
        if publishesPosition {
            pendingOpeningRestore = session.openingPosition
        }
        setPaneActive(publishesPosition)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        session.unwatchAnnotations(self)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // A resize re-flows the clip view; that is not the user scrolling.
        if ttsSessionActive { noteTTSRelayout() }
        placePDFBelowToolbar()
        updateMarginGutter()
        applyFittingScale()
        ttsOverlay.needsDisplay = true
        overlay.needsLayout = true
        scheduleFirstDrawnCheckIfNeeded()
    }

    /// The page gives up room for notes only once the book has one.
    var wantsMarginNotes: Bool {
        session.showMarginNotes && session.notes.contains { $0.body.contains { !$0.isWhitespace } }
    }

    /// Reserves a right margin lane beside `pdfView` so notes stay readable in fit-page,
    /// fit-width, zoomed, and two-page layouts.
    func updateMarginGutter(refit: Bool = false) {
        let gutter = MarginLayout.pdfGutterWidth(containerWidth: Double(view.bounds.width), showMarginNotes: wantsMarginNotes)
        let target = -max(CGFloat(gutter), helpGutter)
        let changed = pdfTrailing.map { abs($0.constant - target) > 0.5 } ?? false
        if changed {
            pdfTrailing?.constant = target
        }
        lastMarginNotesEnabled = wantsMarginNotes
        if changed, refit {
            view.layoutSubtreeIfNeeded()
            let mode = publishesPosition ? session.fitMode : (lockedFit ?? session.fitMode)
            if mode == .fitPage || mode == .fitWidth {
                lastFitSize = .zero
                applyFittingScale(force: true)
            }
        }
        overlay.needsLayout = true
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
        zeroPDFScrollInsets()
    }

    /// PDFKit's clip view is not flipped, and any content inset on it breaks PDFKit's
    /// click tracking, selection geometry, and scroll clamping. Keep every edge at zero.
    func zeroPDFScrollInsets() {
        guard let scroll = enclosingScrollClip(in: pdfView)?.enclosingScrollView else { return }
        scroll.automaticallyAdjustsContentInsets = false
        let insets = scroll.contentInsets
        if insets.top != 0 || insets.bottom != 0 || insets.left != 0 || insets.right != 0 {
            scroll.contentInsets = NSEdgeInsets()
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        // Layout during appearance can still be short of the final window size.
        lastFitSize = .zero
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.updateMarginGutter()
            self.view.layoutSubtreeIfNeeded()
            self.applyFittingScale(force: true)
            self.applyOpeningPositionIfNeeded()
            if let stickJump = self.stickJump {
                self.showJump(stickJump, flash: false)
            }
            self.stickJump = nil
            self.pendingOpeningRestore = nil
            self.didFinishOpeningLayout = true
            self.overlay.needsLayout = true
            self.session.finishViewRestore()
        }
        observesScrolling = true
        observeScrollClip()
    }

    /// PDFKit can rebuild its scroll views, so this follows the current one.
    private func observeScrollClip() {
        guard observesScrolling, let clip = enclosingScrollClip(in: pdfView) else { return }
        zeroPDFScrollInsets()
        guard clip !== observedClip else { return }
        let center = NotificationCenter.default
        if let old = observedClip {
            center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: old)
            if let scroll = old.enclosingScrollView {
                center.removeObserver(self, name: NSScrollView.willStartLiveScrollNotification, object: scroll)
                center.removeObserver(self, name: NSScrollView.willStartLiveMagnifyNotification, object: scroll)
            }
        }
        observedClip = clip
        clip.postsBoundsChangedNotifications = true
        center.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
        if let scroll = clip.enclosingScrollView {
            if pdfView.document != nil {
                scroll.allowsMagnification = true
            }
            center.addObserver(self, selector: #selector(userBeganScrolling), name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            center.addObserver(self, selector: #selector(userBeganMagnifying), name: NSScrollView.willStartLiveMagnifyNotification, object: scroll)
        }
    }

    @objc private func visiblePagesChanged() {
        ttsOverlay.needsDisplay = true
        overlay.needsLayout = true
    }

    /// Fit modes track the view size, the way Preview's Zoom to Fit does.
    /// Actual size and a custom scale are applied once, after the view has a real size.
    func applyFittingScale(force: Bool = false) {
        guard view.window != nil else { return }
        let bounds = pdfView.bounds
        guard bounds.width > 160, bounds.height > 160, pdfView.document != nil else { return }
        // Only hold the current destination during post-opening resizes; during initial
        // layout the view is still on page 1 and must land on the opening position after scaling.
        let anchored = (didFinishOpeningLayout
            && stickJump == nil
            && session.pendingMarkReveal == nil
            && session.pendingReaderLink == nil
            && pendingOpeningRestore == nil)
            ? pdfView.currentDestination
            : nil
        let mode: FitMode = {
            if !publishesPosition, let lockedFit { return lockedFit }
            return session.hasSavedViewState ? session.fitMode : .fitPage
        }()
        switch mode {
        case .fitPage:
            guard force || bounds.size != lastFitSize else {
                applyOpeningPositionIfNeeded()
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
            guard force || bounds.size != lastFitSize else {
                applyOpeningPositionIfNeeded()
                return
            }
            lastFitSize = bounds.size
            fitWidth(for: openingTargetPage())
        case .actual:
            guard lastFitSize == .zero else {
                applyOpeningPositionIfNeeded()
                return
            }
            lastFitSize = bounds.size
            suppressScaleSave = true
            pdfView.autoScales = false
            pdfView.scaleFactor = 1
            suppressScaleSave = false
        case .custom:
            guard lastFitSize == .zero else {
                applyOpeningPositionIfNeeded()
                return
            }
            lastFitSize = bounds.size
            suppressScaleSave = true
            pdfView.autoScales = false
            let scale = min(max(lockedZoom ?? session.zoom, pdfView.minScaleFactor), pdfView.maxScaleFactor)
            pdfView.scaleFactor = scale
            suppressScaleSave = false
        }
        if let anchored {
            suppressScaleSave = true
            pdfView.go(to: anchored)
            suppressScaleSave = false
        }
        applyOpeningPositionIfNeeded()
    }

    private func openingTargetPage() -> PDFPage? {
        guard !didFinishOpeningLayout, let document = pdfView.document else { return nil }
        let pageNumber = session.pendingMarkReveal?.page ?? pendingOpeningRestore?.page ?? session.page
        let index = min(max(pageNumber - 1, 0), max(document.pageCount - 1, 0))
        return document.page(at: index)
    }

    override func viewWillDisappear() {
        capturePositionForSave()
        super.viewWillDisappear()
    }

    func freezeLayout() {
        lockedFit = session.fitMode
        lockedZoom = Double(pdfView.scaleFactor)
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
        overlay.needsLayout = true
        // The new layout exists only after this pass.
        DispatchQueue.main.async { [weak self] in
            self?.observeScrollClip()
            self?.ttsOverlay.needsDisplay = true
            self?.overlay.needsLayout = true
        }
    }

    func setContactSheet(_ visible: Bool) {
        if visible {
            noteEditor?.closeIfShown()
            closeHelp()
        }
        contactHost?.view.removeFromSuperview()
        contactHost = nil
        pdfView.isHidden = visible
        marginRail.isHidden = visible
        overlay.isHidden = visible
        ttsOverlay.isHidden = visible
        helpOverlay.isHidden = visible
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
        fitWidth(for: nil)
    }

    func fitWidth(for targetPage: PDFPage?) {
        pdfView.autoScales = false
        guard let page = targetPage ?? pdfView.currentPage else { return }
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

    func refreshPaneTitle() {
        let title = session.bookURL.deletingPathExtension().lastPathComponent
        titleStrip.show(title: title, page: "p. \(displayedPageNumber())")
    }

    func search(_ query: String, explicitAdvance: Bool = true) {
        findController?.search(query, explicitAdvance: explicitAdvance)
    }

    @objc private func findFromBar() {
        search(findBar.stringValue.isEmpty ? session.findQuery : findBar.stringValue, explicitAdvance: FindCommit.isExplicitAdvance())
    }

    func findNext() { findController?.stepMatch(forward: true) }
    func findPrevious() { findController?.stepMatch(forward: false) }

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
        if !didFinishOpeningLayout && (session.viewRestorePending || pendingOpeningRestore != nil) { return }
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
        session.updatePage(number, count: document.pageCount, section: session.outline.outlineTitle(atPage: number))
        session.rememberScroll(currentPosition())
        overlay.needsLayout = true
    }

    @objc private func scrolled() {
        if publishesPosition, didFinishOpeningLayout || !session.viewRestorePending {
            session.rememberScroll(currentPosition())
        }
        overlay.needsLayout = true
        reportHelpPlace()
        ttsOverlay.needsDisplay = true
        reportUserScrollIfNeeded()
    }

    private func closeHelp() {
        (view.window?.windowController as? ReaderWindowController)?.closeHelp()
    }

    /// Trackpad and wheel gestures are always the user's, even inside the bridge's own scroll window.
    @objc func userBeganScrolling() {
        cancelPendingOpeningRestore()
        noteUserNavigation()
    }

    @objc private func userBeganMagnifying() {
        if ttsSessionActive { beginTTSProgrammaticScroll(0.5) }
    }

    @objc private func scaleChanged() {
        ttsOverlay.needsDisplay = true
        overlay.needsLayout = true
        if ttsSessionActive { beginTTSProgrammaticScroll(0.4) }
        guard !suppressScaleSave else { return }
        guard pdfView.bounds.width > 160, pdfView.bounds.height > 160 else { return }
        let scale = pdfView.scaleFactor
        guard scale.isFinite, scale > 0.05 else { return }
        if pdfView.autoScales {
            storeZoom(scale, fit: .fitPage)
        } else if abs(scale - 1) < 0.001 && (lockedFit ?? session.fitMode) == .actual {
            storeZoom(1, fit: .actual)
        } else {
            storeZoom(scale, fit: .custom)
        }
    }

    func enclosingScrollClip(in view: NSView) -> NSClipView? {
        if let scroll = view as? NSScrollView { return scroll.contentView }
        for subview in view.subviews {
            if let found = enclosingScrollClip(in: subview) { return found }
        }
        return nil
    }
}
