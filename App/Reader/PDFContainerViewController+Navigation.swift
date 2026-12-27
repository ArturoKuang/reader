import AppKit
import PDFKit
import ReaderCore

extension PDFContainerViewController {
    // MARK: - Annotations & Rotations

    func refreshAnnotations() {
        let docPath = session.bookURL.path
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
            let rects = highlight.rects.isEmpty
                ? PDFStoredRects.lines(of: highlight.quote, before: highlight.prefix, after: highlight.suffix, on: page)
                : highlight.rects.map(PDFStoredRects.highlightBounds)
            for bounds in rects {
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
        underlinedPages = []
        underlineVisiblePages()
        if lastMarginNotesEnabled != wantsMarginNotes {
            updateMarginGutter(refit: true)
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
    }

    /// A yellow line under the words the reader wrote about or kept, added as each page comes into view.
    func underlineVisiblePages() {
        guard let document = pdfView.document else { return }
        for page in pdfView.visiblePages {
            let number = document.index(for: page) + 1
            guard underlinedPages.insert(number).inserted else { continue }
            func underline(_ lines: [NSRect], id: String) {
                for line in lines {
                    let annotation = NoteLineAnnotation(under: line)
                    page.addAnnotation(annotation)
                    annotations.append(annotation)
                    highlightIDs[ObjectIdentifier(annotation)] = id
                }
            }
            for item in session.annotations where item.page == number && item.hasNote {
                if item.highlight == nil, HelpSize.of(item.quote) == .argument { continue }
                underline(lines(of: item, on: page), id: item.id)
            }
            for word in session.words {
                for lookup in word.lookups where lookup.page == number {
                    underline(PDFStoredRects.lines(of: lookup.quote, before: lookup.prefix, after: lookup.suffix, on: page), id: word.id)
                }
            }
        }
    }

    /// The lines of a saved passage. The stored rects name one occurrence exactly.
    func lines(of item: Annotation, on page: PDFPage) -> [NSRect] {
        let stored = item.rects.filter { $0.count >= 4 }.map(PDFStoredRects.pageRect)
        guard stored.isEmpty else { return stored }
        let key = [String(page.pageRef?.pageNumber ?? 0), item.id, item.quote].joined(separator: "\n")
        if let known = passageLines[key] { return known }
        let place = item.readingPosition
        let found = PDFStoredRects.lines(of: item.quote, before: place.prefix ?? "", after: place.suffix ?? "", on: page)
        passageLines[key] = found
        return found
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
        let ids = page.annotations.filter { $0.bounds.contains(pagePoint) }.compactMap { highlightIDs[ObjectIdentifier($0)] }
        return ids.first { !$0.hasPrefix("w_") }
    }

    /// The kept word under the pointer. It comes before a highlight around it, being the smaller target.
    func keptWord(atViewPoint point: NSPoint) -> (note: EarlierNote, rect: NSRect)? {
        guard let page = pdfView.page(for: point, nearest: false) else { return nil }
        let pagePoint = pdfView.convert(point, to: page)
        for annotation in page.annotations where annotation.bounds.contains(pagePoint) {
            guard let id = highlightIDs[ObjectIdentifier(annotation)], id.hasPrefix("w_"),
                  let note = session.earlierNotes.first(where: { $0.id == id }) else { continue }
            return (note, pdfView.convert(annotation.bounds, from: page))
        }
        return nil
    }

    // MARK: - Reveal, Deep Links, and Position

    func cancelPendingOpeningRestore() {
        pendingOpeningRestore = nil
        didRestorePosition = true
        session.finishViewRestoreNow()
    }

    func applyOpeningPositionIfNeeded() {
        if let pending = session.pendingMarkReveal {
            guard pdfView.bounds.width > 160, pdfView.document != nil else { return }
            session.pendingMarkReveal = nil
            pendingOpeningRestore = nil
            didRestorePosition = true
            applyReveal(pending, userInitiated: false)
            pinPageFromMark(pending)
            return
        }
        guard publishesPosition else {
            didRestorePosition = true
            return
        }
        guard pdfView.bounds.width > 160, pdfView.document != nil else { return }
        if session.pendingReaderLink != nil {
            pendingOpeningRestore = nil
            didRestorePosition = true
            applyPendingLinkNow()
            return
        }
        if let stickJump {
            pendingOpeningRestore = nil
            didRestorePosition = true
            showJump(stickJump, flash: false)
            return
        }
        if let opening = pendingOpeningRestore {
            didRestorePosition = true
            applyReveal(opening, userInitiated: false)
            return
        }
        if !didRestorePosition {
            didRestorePosition = true
        }
    }

    func capturePositionForSave() {
        guard publishesPosition, didFinishOpeningLayout || !session.viewRestorePending else { return }
        session.rememberScroll(currentPosition())
    }

    func lineInView() -> String? {
        let top = NSPoint(x: pdfView.bounds.midX, y: pdfView.bounds.maxY - 24)
        guard let page = pdfView.page(for: top, nearest: true), let text = page.string else { return nil }
        let sheet = page.bounds(for: pdfView.displayBox)
        let visible = pdfView.convert(pdfView.bounds, to: page).intersection(sheet)
        // The whole width of the page, so a zoomed-in margin does not cut lines short.
        let strip = NSRect(x: sheet.minX, y: visible.minY, width: sheet.width, height: visible.height)
        guard !visible.isEmpty, let shown = page.selection(for: strip), shown.numberOfTextRanges(on: page) > 0 else { return nil }
        return ReadingLine.at(shown.range(at: 0, on: page).location, onPrintedPage: text)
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
        cancelPendingOpeningRestore()
        noteUserNavigation()
        pdfView.goToNextPage(nil)
    }

    func previousPage() {
        cancelPendingOpeningRestore()
        noteUserNavigation()
        pdfView.goToPreviousPage(nil)
    }

    func goBack() -> Bool {
        guard pdfView.canGoBack else { return false }
        cancelPendingOpeningRestore()
        noteUserNavigation()
        pdfView.goBack(pdfView)
        return true
    }

    func goForward() -> Bool {
        guard pdfView.canGoForward else { return false }
        cancelPendingOpeningRestore()
        noteUserNavigation()
        pdfView.goForward(pdfView)
        return true
    }

    func tearDown() {
        noteEditor?.closeIfShown()
        overlay.onLayout = nil
        ttsScrollTimer?.invalidate()
        ttsScrollTimer = nil
        findController = nil
        NotificationCenter.default.removeObserver(self)
        session.unwatchAnnotations(self)
        help = nil
        helpOverlay.pdfView = nil
        helpOverlay.removeFromSuperview()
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
        overlay.railView = nil
        overlay.linesOf = nil
        overlay.onPeekEcho = nil
        overlay.onHoverEcho = nil
        overlay.removeFromSuperview()
        marginRail.pdfView = nil
        marginRail.removeFromSuperview()
        pdfView.session = nil
        pdfView.onMouseUp = nil
        pdfView.highlightIDAt = nil
        pdfView.onOpenHighlight = nil
        pdfView.onClickWordAt = nil
        pdfView.prepareSelection = nil
        pdfView.onReadAloud = nil
        pdfView.isTTSActive = nil
        pdfView.onTTSMouseDown = nil
        pdfView.onTTSClickSeek = nil
        pdfView.containsSelectionAt = nil
        pdfView.beginFind = nil
        pdfView.onPageDrawn = nil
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
        let section = position.section ?? session.outline.outlineTitle(atPage: number) ?? session.sectionTitle
        if publishesPosition {
            let count = pdfView.document?.pageCount ?? session.pageCount
            session.updatePage(number, count: max(count, 1), section: section)
        }
        refreshPaneTitle()
        // Hold through PDFKit's follow-up pageChanged, then allow normal updates.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.pinnedRevealPage == number {
                if self.publishesPosition {
                    let count = self.pdfView.document?.pageCount ?? self.session.pageCount
                    self.session.updatePage(number, count: max(count, 1), section: section)
                    self.refreshPaneTitle()
                }
                self.pinnedRevealPage = nil
            }
        }
    }

    func reveal(_ position: ReadingPosition) {
        cancelPendingOpeningRestore()
        applyReveal(position, userInitiated: true)
    }

    func applyReveal(_ position: ReadingPosition, userInitiated: Bool) {
        guard let document = pdfView.document else { return }
        let index = min(max((position.page ?? 1) - 1, 0), max(document.pageCount - 1, 0))
        guard let page = document.page(at: index) else { return }
        if userInitiated {
            noteUserNavigation()
        }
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
            let range = pageText.range(of: quote, options: [.caseInsensitive, .diacriticInsensitive]).map { NSRange($0, in: pageText) }
            if let range = range ?? ReadingLine.find(quote, in: pageText), let selection = page.selection(for: range) {
                if position.readsOn {
                    let line = (selection.selectionsByLine().first ?? selection).bounds(for: page)
                    pdfView.go(to: PDFDestination(page: page, at: NSPoint(x: bounds.minX, y: line.maxY + 10)))
                } else {
                    pdfView.go(to: selection)
                    flashRect(selection.bounds(for: page), on: page)
                }
            }
        }
        pinPageFromMark(position)
        overlay.needsLayout = true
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

    func noteRect(for id: String, reveal: Bool = false) -> NSRect? {
        guard let item = session.annotation(matching: id),
              let pageNumber = item.page,
              let page = pdfView.document?.page(at: pageNumber - 1) else { return nil }
        let lines = lines(of: item, on: page)
        let rect = lines.first.map { lines.dropFirst().reduce($0) { $0.union($1) } } ?? page.bounds(for: pdfView.displayBox)
        if reveal, !pdfView.convert(rect, from: page).intersects(pdfView.visibleRect) {
            pdfView.go(to: rect, on: page)
        }
        return pdfView.convert(rect, from: page)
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
        pendingOpeningRestore = nil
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
            applyReveal(ReadingPosition(page: document.index(for: page) + 1, scrollY: jump.scrollY, pdfY: jump.pdfY), userInitiated: false)
        }
        let number = document.index(for: page) + 1
        session.updatePage(number, count: document.pageCount, section: session.outline.outlineTitle(atPage: number))
        if didFinishOpeningLayout {
            stickJump = nil
        }
        overlay.needsLayout = true
    }

    func flashRect(_ rect: NSRect, on page: PDFPage, duration: TimeInterval = 1.2) {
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
