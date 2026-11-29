import AppKit
import PDFKit
import QuartzCore
import ReaderCore

/// Read Aloud for PDFs. The sentence and word are drawn by `PDFTTSOverlay`;
/// PDFKit's own annotations are never touched.
extension PDFContainerViewController: TTSDocumentBridge {
    /// How long after the bridge moves the view that scrolling still counts as its own.
    static let programmaticScrollWindow: TimeInterval = 0.55

    // MARK: Plan

    func buildTTSChapters(completion: @escaping ([TTSChapterPlan]) -> Void) {
        guard let document = pdfView.document else { return completion([]) }
        // PDFKit text extraction stays on the main thread; only the planning moves off it.
        let pages = (0..<document.pageCount).map {
            TTSTextPlanner.PageSource(pageIndex: $0, text: document.page(at: $0)?.string ?? "")
        }
        let outline = session.outline.compactMap { row in
            row.page.map { TTSTextPlanner.OutlineBound(title: row.title, startPageIndex: $0 - 1) }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let plans = TTSTextPlanner.planPDF(pages: pages, outline: outline)
            DispatchQueue.main.async { completion(plans) }
        }
    }

    func currentTTSViewportStart(in chapters: [TTSChapterPlan]) -> (chapterIndex: Int, segmentIndex: Int, utf16Offset: Int) {
        guard let document = pdfView.document, let current = pdfView.currentPage else { return (0, 0, 0) }
        let pageIndex = document.index(for: current)
        let visibleTop = pdfView.convert(pdfView.bounds, to: current).maxY
        var last = (chapterIndex: 0, segmentIndex: 0, utf16Offset: 0)
        for (chapterIndex, chapter) in chapters.enumerated() {
            for (segmentIndex, segment) in chapter.segments.enumerated() {
                guard case .pdf(let segmentPage, let range) = segment.locator else { continue }
                last = (chapterIndex, segmentIndex, 0)
                if segmentPage < pageIndex { continue }
                // The first segment after the current page, when the page itself has no text left.
                if segmentPage > pageIndex { return last }
                guard let bounds = lineBounds(of: range.nsRange, on: current) else { continue }
                // Its middle is at or below the top edge, so a line cut off above is skipped.
                if bounds.midY <= visibleTop { return last }
            }
        }
        return last
    }

    // MARK: Highlight

    func applyTTSHighlight(chapter: TTSChapterPlan, segment: TTSDocumentSegment, wordRangeInSegment: NSRange?, intent: TTSScrollIntent) {
        guard case .pdf(let pageIndex, let range) = segment.locator, let page = pdfView.document?.page(at: pageIndex) else {
            ttsOverlay.highlight = nil
            return
        }
        let sentenceRange = range.nsRange
        let sentence: [NSRect]
        if let cached = ttsSentenceCache, cached.pageIndex == pageIndex, cached.range == sentenceRange {
            sentence = cached.rects
        } else {
            sentence = lineRects(of: sentenceRange, on: page)
            ttsSentenceCache = (pageIndex, sentenceRange, sentence)
        }
        let word = wordRangeInSegment.map {
            lineRects(of: segment.locator.sourceRange(forSegmentRange: TTSUTF16Range($0)).nsRange, on: page)
        } ?? []
        ttsOverlay.highlight = PDFTTSOverlay.Highlight(
            page: page, sentence: sentence, word: word, expectsWord: wordRangeInSegment != nil
        )
        revealTTSHighlight(intent, animated: true)
    }

    func clearTTSHighlight() {
        ttsOverlay.highlight = nil
        ttsSentenceCache = nil
        ttsFollowPlanner.reset()
        cancelTTSScrollAnimation()
    }

    func clearTTSSelection() {
        pdfView.clearSelection()
    }

    func scrollToActiveTTSHighlight(animated: Bool) {
        revealTTSHighlight(.recenter, animated: animated)
    }

    func setTTSBottomInset(_ inset: CGFloat) {
        ttsSessionActive = inset > 0
        guard let scroll = enclosingScrollClip(in: pdfView)?.enclosingScrollView else { return }
        beginTTSProgrammaticScroll()
        scroll.automaticallyAdjustsContentInsets = false
        var insets = scroll.contentInsets
        insets.bottom = inset
        scroll.contentInsets = insets
    }

    /// PDF pages stay white, so the pill only follows the window's appearance.
    var preferredTTSAppearanceIsDark: Bool {
        view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    // MARK: Read from here

    /// Reads from the selection if the point is inside it, otherwise from the word at the point.
    /// A selection somewhere else is never reused.
    func readAloud(at point: NSPoint) {
        guard let window = view.window?.windowController as? ReaderWindowController else { return }
        if let selection = pdfView.currentSelection, hasActiveSelection, contains(selection, point: point) {
            captureSelection(showBar: false)
            if let context = session.selection { return window.startReading(from: context, in: self) }
        }
        guard let document = pdfView.document, let page = pdfView.page(for: point, nearest: true),
              let word = page.selectionForWord(at: pdfView.convert(point, to: page)),
              let text = word.string, text.contains(where: { !$0.isWhitespace }) else {
            return window.startReading(.viewport, in: self, key: nil)
        }
        let pageIndex = document.index(for: page)
        let position = ttsPosition(of: word)
        let anchor = TTSStartAnchor.position(
            pageOrSection: pageIndex, utf16Offset: position?.utf16Offset,
            fallback: TTSQuoteAnchor(text: text, pageOrSection: pageIndex)
        )
        window.startReading(anchor, in: self, key: TTSStartKey(pane: ObjectIdentifier(self), position: position, text: text))
    }

    /// Where a selection starts in its page's text. `PDFPage.characterIndex(at:)` is not
    /// used: it skips the line breaks that `string` contains, so it drifts down the page.
    func ttsPosition(of selection: PDFSelection) -> TTSTextPosition? {
        guard let document = pdfView.document, let page = selection.pages.first,
              selection.numberOfTextRanges(on: page) > 0, let selected = selection.string, let text = page.string,
              let offset = TTSStartResolver.verifiedOffset(selection.range(at: 0, on: page).location, of: selected, in: text)
        else { return nil }
        return TTSTextPosition(pageOrSection: document.index(for: page), utf16Offset: offset)
    }

    private func contains(_ selection: PDFSelection, point: NSPoint) -> Bool {
        selection.selectionsByLine().contains { line in
            line.pages.contains { pdfView.convert(line.bounds(for: $0), from: $0).insetBy(dx: -2, dy: -2).contains(point) }
        }
    }

    // MARK: Scrolling

    /// Marks the next scroll notifications as the bridge's own.
    func beginTTSProgrammaticScroll(_ duration: TimeInterval = PDFContainerViewController.programmaticScrollWindow) {
        ttsProgrammaticUntil = max(ttsProgrammaticUntil, Date().addingTimeInterval(duration))
    }

    /// True for a scroll the user did, which detaches follow-text.
    func reportUserScrollIfNeeded(always: Bool = false) {
        guard ttsSessionActive, always || Date() > ttsProgrammaticUntil else { return }
        onManualScrollDuringTTS?()
    }

    /// Stops a follow animation where it is, so it cannot override the reader's own scrolling.
    func cancelTTSScrollAnimation() {
        ttsScrollTimer?.invalidate()
        ttsScrollTimer = nil
        ttsScrollSpring.stop()
    }

    /// Glides the spoken line to eye level when `TTSFollowPlanner` says the intent calls for it.
    private func revealTTSHighlight(_ intent: TTSScrollIntent, animated: Bool) {
        guard intent != .none, let highlight = ttsOverlay.highlight, let document = pdfView.document else { return }
        // A word without rects keeps the last anchor; only a jump settles for the sentence.
        let fallback = intent == .recenter || !highlight.expectsWord ? highlight.sentence.first : nil
        guard let line = highlight.word.first ?? fallback else { return }
        let identity = TTSFollowLine(container: document.index(for: highlight.page), mid: line.midY, height: line.height)
        guard ttsFollowPlanner.wants(intent, line: identity) else { return }
        let continuous = pdfView.displayMode == .singlePageContinuous || pdfView.displayMode == .twoUpContinuous
        if !continuous, !pdfView.visiblePages.contains(highlight.page) {
            cancelTTSScrollAnimation()
            beginTTSProgrammaticScroll()
            pdfView.go(to: highlight.page)
            pdfView.layoutSubtreeIfNeeded()
        }
        guard let rect = ttsOverlay.viewRects([line], on: highlight.page).first,
              let clip = enclosingScrollClip(in: pdfView) else { return }
        // Clip coordinates already account for flipping and scroll view magnification.
        let middle = clip.convert(NSPoint(x: rect.midX, y: rect.midY), from: ttsOverlay)
        let axis = scrollAxis(of: clip)
        guard let offset = ttsFollowPlanner.plan(
            intent, line: identity, lineMidY: axis.contentY(middle.y), viewport: axis.viewport
        ) else { return }
        scroll(
            clip,
            toY: axis.originY(forOffset: offset),
            intent: intent,
            viewportHeight: axis.viewportHeight,
            animated: animated
        )
    }

    /// The origins that keep the document in view, with room to lift its end above the player.
    /// `constrainBoundsRect` and `setBoundsOrigin` are not used: PDFKit's clip view shifts both by the inset.
    private func scrollAxis(of clip: NSClipView) -> TTSScrollAxis {
        let bounds = clip.bounds
        let document = clip.documentView?.frame ?? bounds
        let insets = clip.contentInsets
        let before = clip.isFlipped ? insets.top : insets.bottom
        let after = clip.isFlipped ? insets.bottom : insets.top
        var lowest = document.minY - before
        var highest = document.maxY - bounds.height + after
        // A document that fits does not scroll.
        if document.height <= bounds.height || highest < lowest {
            lowest = bounds.origin.y
            highest = bounds.origin.y
        }
        return TTSScrollAxis(
            originY: bounds.origin.y, viewportHeight: bounds.height,
            minOriginY: lowest, maxOriginY: highest, isFlipped: clip.isFlipped,
            topInset: insets.top, bottomInset: insets.bottom
        )
    }

    private func scroll(
        _ clip: NSClipView,
        toY target: CGFloat,
        intent: TTSScrollIntent,
        viewportHeight: CGFloat,
        animated: Bool
    ) {
        func move(to y: CGFloat) {
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
            clip.enclosingScrollView?.reflectScrolledClipView(clip)
        }
        let current = clip.bounds.origin.y
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let shouldGlide = animated && !reduceMotion && TTSScrollSpring.shouldAnimate(
            from: Double(current), to: Double(target), viewportHeight: Double(viewportHeight)
        )
        guard shouldGlide else {
            cancelTTSScrollAnimation()
            beginTTSProgrammaticScroll()
            move(to: target)
            return
        }
        let omega = TTSScrollSpring.omega(for: intent)
        // Retarget an in-flight glide without zeroing velocity so rapid lines stay fluid.
        if ttsScrollTimer != nil, ttsScrollSpring.isActive, abs(current - ttsScrollExpectedY) <= 1.5 {
            ttsScrollSpring.retarget(to: Double(target), omega: omega)
            beginTTSProgrammaticScroll()
            return
        }
        cancelTTSScrollAnimation()
        beginTTSProgrammaticScroll()
        ttsScrollSpring.start(from: Double(current), to: Double(target), omega: omega)
        ttsScrollExpectedY = current
        ttsScrollLastTick = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self, weak clip] timer in
            MainActor.assumeIsolated {
                // Something else moved the view, so it is no longer the voice's to move.
                guard let self, let clip, self.ttsScrollSpring.isActive,
                      abs(clip.bounds.origin.y - self.ttsScrollExpectedY) <= 1.5 else {
                    self?.cancelTTSScrollAnimation()
                    timer.invalidate()
                    return
                }
                let now = CACurrentMediaTime()
                let dt = now - self.ttsScrollLastTick
                self.ttsScrollLastTick = now
                let nextY = CGFloat(self.ttsScrollSpring.step(dt: dt))
                self.beginTTSProgrammaticScroll()
                move(to: nextY)
                self.ttsScrollExpectedY = clip.bounds.origin.y
                if !self.ttsScrollSpring.isActive { self.cancelTTSScrollAnimation() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        ttsScrollTimer = timer
    }

    // MARK: Geometry

    /// `range` clipped to the page text. PDFKit returns nothing for ranges past the end.
    private func clamped(_ range: NSRange, on page: PDFPage) -> NSRange? {
        let length = ((page.string ?? "") as NSString).length
        guard range.location >= 0, range.location < length else { return nil }
        let clipped = NSRange(location: range.location, length: min(range.length, length - range.location))
        return clipped.length > 0 ? clipped : nil
    }

    private func lineRects(of range: NSRange, on page: PDFPage) -> [NSRect] {
        guard let range = clamped(range, on: page), let selection = page.selection(for: range) else { return [] }
        return selection.selectionsByLine().map { $0.bounds(for: page) }.filter { $0.width > 0 && $0.height > 0 }
    }

    private func lineBounds(of range: NSRange, on page: PDFPage) -> NSRect? {
        lineRects(of: range, on: page).first
    }
}
