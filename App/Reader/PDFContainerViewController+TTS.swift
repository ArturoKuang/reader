import AppKit
import PDFKit
import QuartzCore
import ReaderCore

/// Read Aloud for PDFs. The sentence and word are drawn by `PDFTTSOverlay`;
/// PDFKit's own annotations are never touched.
extension PDFContainerViewController: TTSDocumentBridge {
    /// How long after a re-layout (page turn, zoom, inset) that scrolling still counts as the bridge's own.
    static let programmaticScrollWindow: TimeInterval = 0.55
    /// The same allowance after the bridge's own scroll call, kept short so the reader's
    /// next move is noticed.
    static let programmaticScrollSettle: TimeInterval = 0.12

    // MARK: Plan

    func buildTTSChapters(completion: @escaping ([TTSChapterPlan]) -> Void) {
        guard let document = pdfView.document else { return completion([]) }
        // PDFKit text and margin geometry extraction stay on the main thread; only planning moves off it.
        let pages = (0..<document.pageCount).map { index -> TTSTextPlanner.PageSource in
            guard let page = document.page(at: index) else {
                return TTSTextPlanner.PageSource(pageIndex: index, text: "")
            }
            let text = page.string ?? ""
            let marginLines = Self.extractTTSMarginLines(on: page, text: text)
            return TTSTextPlanner.PageSource(pageIndex: index, text: text, marginLines: marginLines)
        }
        let outline = session.outline.compactMap { row in
            row.page.map { TTSTextPlanner.OutlineBound(title: row.title, startPageIndex: $0 - 1) }
        }
        let bookTitles = Self.ttsBookTitles(for: document, url: session.bookURL)
        DispatchQueue.global(qos: .userInitiated).async {
            let plans = TTSTextPlanner.planPDF(pages: pages, outline: outline, bookTitles: bookTitles)
            DispatchQueue.main.async { completion(plans) }
        }
    }

    /// Collects candidate book titles from PDF metadata and the filename so running headers
    /// matching the book title are skipped even in short excerpts.
    static func ttsBookTitles(for document: PDFDocument, url: URL) -> [String] {
        var titles: [String] = []
        if let metaTitle = document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String {
            let trimmed = metaTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { titles.append(trimmed) }
        }
        let fileTitle = url.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        if !fileTitle.isEmpty, !titles.contains(fileTitle) {
            titles.append(fileTitle)
        }
        return titles
    }

    /// Extracts visual lines from the top and bottom margin bands of `page` in display-oriented
    /// coordinates so `TTSPDFChromeFilter` can skip running headers, footers, and page numbers
    /// while leaving body lines untouched and keeping UTF-16 locators aligned with `page.string`.
    static func extractTTSMarginLines(on page: PDFPage, text: String) -> [TTSTextPlanner.PageLine] {
        let utf16Length = (text as NSString).length
        guard utf16Length > 0 else { return [] }
        var cropBox = page.bounds(for: .cropBox)
        if cropBox.isEmpty { cropBox = page.bounds(for: .mediaBox) }
        let transform = page.transform(for: .cropBox)
        let displayBox = cropBox.applying(transform)
        guard displayBox.width > 1, displayBox.height > 1 else { return [] }

        let inverse = transform.inverted()
        let bandFraction = TTSPDFChromeFilter.extractionBandFraction
        let bandHeight = displayBox.height * CGFloat(bandFraction)
        let topBand = CGRect(x: displayBox.minX, y: displayBox.maxY - bandHeight, width: displayBox.width, height: bandHeight)
        let bottomBand = CGRect(x: displayBox.minX, y: displayBox.minY, width: displayBox.width, height: bandHeight)

        var lines: [TTSTextPlanner.PageLine] = []
        var seenRanges = Set<TTSUTF16Range>()
        let nsText = text as NSString
        for band in [topBand, bottomBand] {
            let pageRect = band.applying(inverse)
            guard let selection = page.selection(for: pageRect) else { continue }
            for line in selection.selectionsByLine() {
                let rawBounds = line.bounds(for: page)
                guard rawBounds.width > 0, rawBounds.height > 0 else { continue }
                let displayBounds = rawBounds.applying(transform)
                let minY = Double((displayBox.maxY - displayBounds.maxY) / displayBox.height)
                let maxY = Double((displayBox.maxY - displayBounds.minY) / displayBox.height)
                let height = Double(displayBounds.height / displayBox.height)
                let midY = (minY + maxY) * 0.5
                guard midY <= bandFraction || midY >= 1.0 - bandFraction else { continue }

                let rangeCount = line.numberOfTextRanges(on: page)
                var ranges: [TTSUTF16Range] = []
                ranges.reserveCapacity(rangeCount)
                for index in 0..<rangeCount {
                    let nsRange = line.range(at: index, on: page)
                    guard nsRange.location != NSNotFound, nsRange.location >= 0, nsRange.length > 0 else { continue }
                    let end = min(nsRange.location + nsRange.length, utf16Length)
                    guard end > nsRange.location else { continue }
                    let range = TTSUTF16Range(location: nsRange.location, length: end - nsRange.location)
                    if seenRanges.insert(range).inserted {
                        ranges.append(range)
                    }
                }
                guard !ranges.isEmpty else { continue }
                let rawLineText = line.string ?? ranges.map { nsText.substring(with: $0.nsRange) }.joined(separator: " ")
                let trimmed = rawLineText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                lines.append(TTSTextPlanner.PageLine(
                    utf16Ranges: ranges,
                    normalizedMinY: minY,
                    normalizedMaxY: maxY,
                    normalizedHeight: height,
                    text: trimmed
                ))
            }
        }
        return lines
    }

    /// The first segment on the current page that is not above the top edge. A later page
    /// is used only when the current one has nothing to say.
    func currentTTSViewportStart(in chapters: [TTSChapterPlan]) -> (chapterIndex: Int, segmentIndex: Int, utf16Offset: Int) {
        guard let document = pdfView.document, let current = pdfView.currentPage else { return (0, 0, 0) }
        let pageIndex = document.index(for: current)
        var onPage: (chapterIndex: Int, segmentIndex: Int, utf16Offset: Int)?
        var later: (chapterIndex: Int, segmentIndex: Int, utf16Offset: Int)?
        var last = (chapterIndex: 0, segmentIndex: 0, utf16Offset: 0)
        for (chapterIndex, chapter) in chapters.enumerated() {
            for (segmentIndex, segment) in chapter.segments.enumerated() {
                guard case .pdf(let segmentPage, let range) = segment.locator else { continue }
                last = (chapterIndex, segmentIndex, 0)
                if segmentPage > pageIndex, later == nil { later = last }
                guard segmentPage == pageIndex else { continue }
                if onPage == nil { onPage = last }
                guard let bounds = lineBounds(of: range.nsRange, on: current) else { continue }
                // View coordinates read the same way at every page rotation.
                let line = pdfView.convert(bounds, from: current)
                // Its middle is at or below the top edge, so a line cut off above is skipped.
                let visible = pdfView.isFlipped ? line.midY >= pdfView.bounds.minY : line.midY <= pdfView.bounds.maxY
                if visible { return last }
            }
        }
        return onPage ?? later ?? last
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
        ttsOverlay.spotlightEnabled = false
        ttsSentenceCache = nil
        ttsFollowPlanner.reset()
        cancelTTSScrollAnimation()
    }

    func setTTSSpotlight(_ enabled: Bool) {
        ttsOverlay.spotlightEnabled = enabled
    }

    func clearTTSSelection() {
        pdfView.clearSelection()
    }

    func selectText(at locator: TTSSegmentLocator, completion: @escaping (Bool) -> Void) {
        guard case .pdf(let index, let range) = locator, let page = pdfView.document?.page(at: index),
              let selection = page.selection(for: range.nsRange) else { return completion(false) }
        pdfView.setCurrentSelection(selection, animate: false)
        captureSelection(showBar: false)
        completion(session.selection != nil)
    }

    func scrollToActiveTTSHighlight(animated: Bool) {
        revealTTSHighlight(.recenter, animated: animated)
    }

    /// Remembers how much of the pane the player covers. The inset is never applied to
    /// PDFKit's scroll view: a non-zero `contentInsets` on its non-flipped clip view breaks
    /// PDFKit's mouse tracking (one click selects several lines and scrolls the page by
    /// the inset) and its selection coordinates. Follow-text accounts for the pill instead.
    func setTTSBottomInset(_ inset: CGFloat) {
        ttsSessionActive = inset > 0
        // The player takes the place of the strip under the page, and the page moves as it grows.
        if ttsSessionActive { beginTTSProgrammaticScroll() }
        overlay.hidesEchoes = ttsSessionActive || help != nil
        ttsBottomInset = max(0, inset)
        if !ttsSessionActive { cancelTTSScrollAnimation() }
        zeroPDFScrollInsets()
    }

    /// PDF pages stay white, so the pill only follows the window's appearance.
    var preferredTTSAppearanceIsDark: Bool {
        view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    // MARK: Read from here

    /// Reads from the selection if the point is inside it, otherwise from the word at the point.
    /// A selection somewhere else is never reused.
    func readAloud(at point: NSPoint, fallingBackToViewport: Bool = true) {
        guard let window = view.window?.windowController as? ReaderWindowController else { return }
        if selectionContains(point) {
            captureSelection(showBar: false)
            if let context = session.selection { return window.startReading(from: context, in: self) }
        }
        guard let document = pdfView.document, let page = pdfView.page(for: point, nearest: true),
              let word = page.selectionForWord(at: pdfView.convert(point, to: page)),
              let text = word.string, text.contains(where: { !$0.isWhitespace }) else {
            if fallingBackToViewport { window.startReading(.viewport, in: self, key: nil) }
            return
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
              let selected = selection.string, let text = page.string else { return nil }
        let length = (text as NSString).length
        // A selection dragged upward lists its ranges bottom first, so take the lowest.
        let locations = (0..<selection.numberOfTextRanges(on: page))
            .map { selection.range(at: $0, on: page).location }
            .filter { $0 >= 0 && $0 < length }
        guard let first = locations.min() else { return nil }
        // `selection.string` can differ from the page text at hyphenated line wraps and
        // ligatures. PDFKit's own location is then the best answer left.
        let offset = TTSStartResolver.verifiedOffset(first, of: selected, in: text)
            ?? offsetOfOpeningWord(of: selected, near: first, in: text)
            ?? first
        return TTSTextPosition(pageOrSection: document.index(for: page), utf16Offset: offset)
    }

    /// The occurrence of the selection's first word closest to `location`, if one is nearby.
    private func offsetOfOpeningWord(of selected: String, near location: Int, in pageText: String) -> Int? {
        guard let word = selected.split(whereSeparator: \.isWhitespace).first.map(String.init) else { return nil }
        let reach = 32
        let text = pageText as NSString
        let end = min(location + reach + word.utf16.count, text.length)
        var search = NSRange(location: max(location - reach, 0), length: 0)
        search.length = end - search.location
        var best: Int?
        while search.length > 0 {
            let found = text.range(of: word, options: .literal, range: search)
            guard found.location != NSNotFound else { break }
            if best.map({ abs(found.location - location) < abs($0 - location) }) ?? true { best = found.location }
            search = NSRange(location: found.location + 1, length: max(end - found.location - 1, 0))
        }
        return best
    }

    /// True when `point`, in view coordinates, is on the selected text.
    func selectionContains(_ point: NSPoint) -> Bool {
        guard hasActiveSelection, let selection = pdfView.currentSelection else { return false }
        return selection.selectionsByLine().contains { line in
            line.pages.contains { pdfView.convert(line.bounds(for: $0), from: $0).insetBy(dx: -2, dy: -2).contains(point) }
        }
    }

    // MARK: Scrolling

    /// Marks the next scroll notifications as the bridge's own.
    func beginTTSProgrammaticScroll(_ duration: TimeInterval = PDFContainerViewController.programmaticScrollWindow) {
        ttsProgrammaticUntil = max(ttsProgrammaticUntil, Date().addingTimeInterval(duration))
    }

    /// The page is about to move because its view was laid out again, often at a new size.
    func noteTTSRelayout() {
        if view.bounds.size != ttsLaidOutSize { ttsRelayoutUntil = Date().addingTimeInterval(0.3) }
        ttsLaidOutSize = view.bounds.size
        beginTTSProgrammaticScroll(0.3)
    }

    /// True for a scroll the user did, which detaches follow-text.
    func reportUserScrollIfNeeded(always: Bool = false) {
        guard ttsSessionActive, always || (!isProgrammaticScrolling && Date() > ttsProgrammaticUntil) else { return }
        onManualScrollDuringTTS?()
    }

    /// A page jump or navigation key the reader asked for.
    func noteUserNavigation() {
        guard ttsSessionActive else { return }
        cancelTTSScrollAnimation()
        ttsProgrammaticUntil = .distantPast
        reportUserScrollIfNeeded(always: true)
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
        // The page must not move while the reader is pressing on it.
        if intent == .follow, NSEvent.pressedMouseButtons & 1 != 0 { return }
        // A word without rects keeps the last anchor; only a jump settles for the sentence.
        let fallback = intent == .recenter || !highlight.expectsWord ? highlight.sentence.first : nil
        guard let line = highlight.word.first ?? fallback else { return }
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
        // The line is identified as it appears on screen, so rotated pages follow too.
        let shown = clip.convert(rect, from: ttsOverlay)
        let identity = TTSFollowLine(container: document.index(for: highlight.page), mid: shown.midY, height: shown.height)
        let axis = scrollAxis(of: clip)
        guard let offset = ttsFollowPlanner.plan(
            intent, line: identity, lineMidY: axis.contentY(shown.midY), viewport: axis.viewport
        ) else { return }
        scroll(
            clip,
            toY: axis.originY(forOffset: offset),
            intent: intent,
            viewportHeight: axis.viewportHeight,
            animated: animated
        )
    }

    /// The origins the clip view really accepts. The player's height is passed as
    /// `bottomInset` so eye level sits in the area above it, but the scroll range is not
    /// widened for it (see `setTTSBottomInset`).
    func scrollAxis(of clip: NSClipView) -> TTSScrollAxis {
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
            topInset: insets.top, bottomInset: max(insets.bottom, ttsBottomInset)
        )
    }

    private func scroll(
        _ clip: NSClipView,
        toY target: CGFloat,
        intent: TTSScrollIntent,
        viewportHeight: CGFloat,
        animated: Bool
    ) {
        // Each frame marks only a short settle window, so the reader's own scroll is noticed mid-glide.
        func move(to y: CGFloat) {
            isProgrammaticScrolling = true
            defer { isProgrammaticScrolling = false }
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
            clip.enclosingScrollView?.reflectScrolledClipView(clip)
            beginTTSProgrammaticScroll(Self.programmaticScrollSettle)
        }
        let current = clip.bounds.origin.y
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let shouldGlide = animated && !reduceMotion && TTSScrollSpring.shouldAnimate(
            from: Double(current), to: Double(target), viewportHeight: Double(viewportHeight)
        )
        guard shouldGlide else {
            cancelTTSScrollAnimation()
            move(to: target)
            return
        }
        let omega = TTSScrollSpring.omega(for: intent)
        // Retarget an in-flight glide without zeroing velocity so rapid lines stay fluid.
        if ttsScrollTimer != nil, ttsScrollSpring.isActive, abs(current - ttsScrollExpectedY) <= 1.5 {
            ttsScrollSpring.retarget(to: Double(target), omega: omega)
            return
        }
        cancelTTSScrollAnimation()
        ttsScrollSpring.start(from: Double(current), to: Double(target), omega: omega)
        ttsScrollExpectedY = current
        ttsScrollLastTick = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self, weak clip] timer in
            MainActor.assumeIsolated {
                // Something else moved the view, so it is no longer the voice's to move.
                guard let self, let clip, self.ttsScrollSpring.isActive else {
                    self?.cancelTTSScrollAnimation()
                    timer.invalidate()
                    return
                }
                guard abs(clip.bounds.origin.y - self.ttsScrollExpectedY) <= 1.5 else {
                    self.cancelTTSScrollAnimation()
                    timer.invalidate()
                    // After a resize the next spoken line brings the view along again.
                    if Date() > self.ttsRelayoutUntil { self.noteUserNavigation() }
                    return
                }
                let now = CACurrentMediaTime()
                let dt = now - self.ttsScrollLastTick
                self.ttsScrollLastTick = now
                let nextY = CGFloat(self.ttsScrollSpring.step(dt: dt))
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
