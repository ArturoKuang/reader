import AppKit
import PDFKit
import ReaderCore

extension PDFContainerViewController {
    // MARK: - Annotations & Rotations

    func refreshAnnotations() {
        let docPath = session.bookURL.path
        if !AppMetrics.shared.hasActive(.annotationsPaint, key: docPath),
           !session.highlights.isEmpty || !session.notes.isEmpty {
            AppMetrics.shared.begin(
                .annotationsPaint,
                key: docPath,
                document: docPath,
                info: ["kind": "pdf"]
            )
        }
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
            let rects = highlight.rects.isEmpty ? PDFStoredRects.lineRects(forQuote: highlight.quote, on: page) : highlight.rects
            for rect in rects {
                let bounds = PDFStoredRects.highlightBounds(rect)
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
            document: docPath,
            info: [
                "kind": "pdf",
                "highlights": "\(session.highlights.count)",
                "notes": "\(session.notes.count)",
            ]
        )
        AppMetrics.shared.end(
            .annotationsPaint,
            key: docPath,
            extraInfo: [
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

    func scheduleFirstDrawnCheckIfNeeded() {
        guard !didEmitFirstDrawn,
              view.window != nil,
              pdfView.document != nil,
              pdfView.bounds.width > 0,
              !pdfView.visiblePages.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            self?.emitFirstDrawnIfNeeded()
        }
    }

    func handlePageDrawn() {
        emitFirstDrawnIfNeeded()
        let docPath = session.bookURL.path
        if AppMetrics.shared.hasActive(.pageTurn, key: docPath) {
            AppMetrics.shared.end(
                .pageTurn,
                key: docPath,
                extraInfo: ["page": "\(displayedPageNumber())"]
            )
        }
    }

    func beginPageTurnMetric(direction: String) {
        let docPath = session.bookURL.path
        AppMetrics.shared.begin(
            .pageTurn,
            key: docPath,
            document: docPath,
            info: ["kind": "pdf", "direction": direction]
        )
    }

    func finishPageTurnAfterPageChanged() {
        let docPath = session.bookURL.path
        if AppMetrics.shared.hasActive(.pageTurn, key: docPath) {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                AppMetrics.shared.end(
                    .pageTurn,
                    key: docPath,
                    extraInfo: ["page": "\(self.displayedPageNumber())"]
                )
            }
        }
    }

    func emitFirstDrawnIfNeeded() {
        guard !didEmitFirstDrawn,
              pdfView.document != nil,
              !pdfView.visiblePages.isEmpty else { return }
        didEmitFirstDrawn = true
        let page = "\(displayedPageNumber())"
        let docPath = session.bookURL.path
        ReaderSignals.emit(
            ReaderSignals.pageFirstDrawn,
            object: self,
            document: docPath,
            info: [
                "kind": "pdf",
                "page": page,
            ]
        )
        AppMetrics.shared.endOpen(document: docPath, extraInfo: ["page": page])
    }

    func applyDisplayedRotations() {
        guard let document = pdfView.document else { return }
        for (key, rotation) in session.package.state.rotations {
            guard let number = Int(key), let page = document.page(at: number - 1) else { continue }
            if page.rotation != rotation { page.rotation = rotation }
        }
    }

    func highlightID(atViewPoint point: NSPoint) -> String? {
        guard let page = pdfView.page(for: point, nearest: true) else { return nil }
        let pagePoint = pdfView.convert(point, to: page)
        for annotation in page.annotations where annotation.bounds.contains(pagePoint) {
            if let id = highlightIDs[ObjectIdentifier(annotation)] { return id }
        }
        return nil
    }

    // MARK: - Reveal, Deep Links, and Position

    func restorePositionOnce() {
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

    func capturePositionForSave() {
        guard publishesPosition else { return }
        session.rememberScroll(currentPosition())
    }

    func publishCurrentPosition() {
        guard let page = pdfView.currentPage, let document = pdfView.document else { return }
        let index = document.index(for: page)
        guard index != NSNotFound else { return }
        let number = index + 1
        session.updatePage(number, count: document.pageCount, section: session.outline.outlineTitle(atPage: number))
        session.rememberZoom(Double(pdfView.scaleFactor), fit: lockedFit ?? session.fitMode)
        session.rememberScroll(currentPosition())
    }

    func nextPage() {
        noteUserNavigation()
        if pdfView.canGoToNextPage {
            beginPageTurnMetric(direction: "next")
        }
        pdfView.goToNextPage(nil)
    }

    func previousPage() {
        noteUserNavigation()
        if pdfView.canGoToPreviousPage {
            beginPageTurnMetric(direction: "previous")
        }
        pdfView.goToPreviousPage(nil)
    }

    func goBack() -> Bool {
        guard pdfView.canGoBack else { return false }
        noteUserNavigation()
        pdfView.goBack(pdfView)
        return true
    }

    func goForward() -> Bool {
        guard pdfView.canGoForward else { return false }
        noteUserNavigation()
        pdfView.goForward(pdfView)
        return true
    }

    func tearDown() {
        ttsScrollTimer?.invalidate()
        ttsScrollTimer = nil
        findController = nil
        NotificationCenter.default.removeObserver(self)
        session.unwatchAnnotations(self)
        lookupPopover.close()
        contactHost?.view.removeFromSuperview()
        contactHost = nil
        for annotation in annotations {
            annotation.page?.removeAnnotation(annotation)
        }
        annotations.removeAll()
        highlightIDs.removeAll()
        ttsOverlay.pdfView = nil
        ttsOverlay.removeFromSuperview()
        overlay.pdfView = nil
        overlay.session = nil
        overlay.removeFromSuperview()
        pdfView.session = nil
        pdfView.onMouseUp = nil
        pdfView.highlightIDAt = nil
        pdfView.onOpenHighlight = nil
        pdfView.prepareSelection = nil
        pdfView.onReadAloud = nil
        pdfView.isTTSActive = nil
        pdfView.onTTSMouseDown = nil
        pdfView.onTTSClickSeek = nil
        pdfView.containsSelectionAt = nil
        pdfView.beginFind = nil
        pdfView.onPageDrawn = nil
        pdfView.onPageTurnKey = nil
        // Do not nil `pdfView.document` here: PDFKit schedules a delayed
        // `-[PDFAccessibilityNodeAnnotation _reinsertAnnotation]` perform that
        // dereferences the document if it is cleared before the view deallocates.
        pdfView.removeFromSuperview()
    }

    /// Prefer the 1-based page stored on the mark, not PDFKit's 0-based index or
    /// the left page of a two-page spread, so the window subtitle stays correct.
    func pinPageFromMark(_ position: ReadingPosition) {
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
        flashRect(selection.bounds(for: page), on: page, duration: 1.0)
    }

    var noteHostView: NSView { pdfView }

    func noteRect(for id: String) -> NSRect? {
        guard let item = session.annotation(matching: id),
              let pageNumber = item.page,
              let page = pdfView.document?.page(at: pageNumber - 1) else { return nil }
        // The stored line rects name this occurrence exactly; a text search finds only the first.
        let stored = item.rects.filter { $0.count >= 4 }
        if !stored.isEmpty {
            let union = stored.dropFirst().reduce(PDFStoredRects.pageRect(stored[0])) { $0.union(PDFStoredRects.pageRect($1)) }
            return pdfView.convert(union, from: page)
        }
        if let string = page.string, let range = string.range(of: item.quote), let selection = page.selection(for: NSRange(range, in: string)) {
            return pdfView.convert(selection.bounds(for: page), from: page)
        }
        return pdfView.convert(page.bounds(for: pdfView.displayBox), from: page)
    }

    func consumePendingJump() {
        guard session.pendingReaderLink != nil, !applyingJump else { return }
        guard view.window != nil, pdfView.bounds.width > 160, pdfView.document != nil else { return }
        // The opening fit ends in `restorePositionOnce`. Applying the link earlier
        // lets that fit put the saved page back on screen.
        if !didRestorePosition { return }
        applyPendingLinkNow()
    }

    func applyPendingLinkNow() {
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

    func showJump(_ jump: PDFJump, flash: Bool) {
        guard !applyingJump, let document = pdfView.document else { return }
        let index = min(max(jump.page - 1, 0), max(document.pageCount - 1, 0))
        guard let page = document.page(at: index) else { return }
        applyingJump = true
        defer { applyingJump = false }
        noteUserNavigation()
        if let rect = PDFStoredRects.union(jump.rects, minExtent: 0.5) {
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
        session.updatePage(number, count: document.pageCount, section: session.outline.outlineTitle(atPage: number))
        if didFinishOpeningLayout {
            stickJump = nil
        }
    }

    private func flashRect(_ rect: NSRect, on page: PDFPage, duration: TimeInterval = 1.2) {
        let flash = PDFAnnotation(bounds: rect, forType: .highlight, withProperties: nil)
        flash.color = NSColor.systemYellow.withAlphaComponent(0.55)
        page.addAnnotation(flash)
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            page.removeAnnotation(flash)
        }
    }

    func displayedPageNumber() -> Int {
        guard let page = pdfView.currentPage, let document = pdfView.document else { return session.page }
        let index = document.index(for: page)
        guard index != NSNotFound else { return session.page }
        return index + 1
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
}
