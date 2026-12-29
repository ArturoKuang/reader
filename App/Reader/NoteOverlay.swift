import AppKit
import PDFKit
import ReaderCore

/// Converts stored `[minX, minY, maxX, maxY]` page-space rects into `NSRect` values.
enum PDFStoredRects {
    /// Exact page rect from a 4-element `[minX, minY, maxX, maxY]` array.
    static func pageRect(_ rect: [Double]) -> NSRect {
        NSRect(x: rect[0], y: rect[1], width: rect[2] - rect[0], height: rect[3] - rect[1])
    }

    /// Highlight bounds with a minimum 4pt extent, tolerating short legacy arrays.
    static func highlightBounds(_ rect: [Double]) -> NSRect {
        let minX = rect[0]
        let minY = rect.count > 1 ? rect[1] : 0
        let maxX = rect.count > 2 ? rect[2] : minX
        let maxY = rect.count > 3 ? rect[3] : minY
        return NSRect(x: minX, y: minY, width: max(maxX - minX, 4), height: max(maxY - minY, 4))
    }

    /// Union of valid stored rects whose width and height exceed `minExtent`.
    static func union(_ rects: [[Double]], minExtent: Double = 0) -> NSRect? {
        var result: NSRect?
        for rect in rects where rect.count >= 4 {
            let width = rect[2] - rect[0]
            let height = rect[3] - rect[1]
            guard width > minExtent, height > minExtent else { continue }
            let next = NSRect(x: rect[0], y: rect[1], width: width, height: height)
            result = result.map { $0.union(next) } ?? next
        }
        return result
    }

    /// One rect per line of text. PDFKit cuts a line in two wherever the file spaces its letters oddly.
    static func lines(_ range: NSRange, on page: PDFPage) -> [NSRect] {
        let pieces = (page.selection(for: range)?.selectionsByLine() ?? []).map { $0.bounds(for: page) }.filter { $0.width > 0.5 && $0.height > 0.5 }
        return pieces.reduce(into: []) { lines, piece in
            guard let last = lines.last, abs(last.midY - piece.midY) < min(last.height, piece.height) / 2,
                  piece.minX - last.maxX < piece.height * 3, piece.minX >= last.minX else { return lines.append(piece) }
            lines[lines.count - 1] = last.union(piece)
        }
    }

    /// The lines of a saved passage. Another device may have broken them elsewhere, so only the letters must agree.
    static func lines(of quote: String, before: String = "", after: String = "", on page: PDFPage) -> [NSRect] {
        guard let text = page.string, let range = LooseText.range(of: quote, in: text, before: before, after: after) else { return [] }
        return lines(range, on: page)
    }
}

/// Re-entrancy-safe scroll forwarding from sibling margin views to `PDFView`'s inner `NSScrollView`.
/// Must NEVER be called from an ancestor of `PDFView` (responder-chain forwarding travels upward).
enum PDFScrollForwarder {
    private static var isForwarding = false

    static func forward(_ event: NSEvent, to pdfView: PDFView?) {
        guard !isForwarding, let pdfView, let scrollView = innerScrollView(in: pdfView) else { return }
        isForwarding = true
        defer { isForwarding = false }
        scrollView.scrollWheel(with: event)
    }

    private static func innerScrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for subview in view.subviews {
            if let found = innerScrollView(in: subview) { return found }
        }
        return nil
    }
}

/// Dynamic `.windowBackgroundColor` container behind `PDFView` and `MarginRailView`.
/// Intentionally does NOT override `scrollWheel(with:)`: as a superview of `PDFView`,
/// forwarding scroll events downward would create an infinite responder-chain cycle.
final class MarginContainerView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }
}

/// Sibling rail to the right of `PDFView`. It forwards trackpad and wheel scrolls into `PDFView`'s scroll view.
final class MarginRailView: NSView {
    weak var pdfView: PDFView?

    override func scrollWheel(with event: NSEvent) {
        PDFScrollForwarder.forward(event, to: pdfView)
    }

    override func magnify(with event: NSEvent) {
        if let pdfView {
            pdfView.magnify(with: event)
            return
        }
        super.magnify(with: event)
    }

    override func smartMagnify(with event: NSEvent) {
        if let pdfView {
            pdfView.smartMagnify(with: event)
            return
        }
        super.smartMagnify(with: event)
    }
}

/// A note at rest beside the line it is about. A short cue names the line when the note had to
/// move away from it.
final class MarginNoteCardView: NSView {
    let annotationID: String
    var onOpen: ((String, Bool) -> Void)?
    var onScrollWheel: ((NSEvent) -> Void)?

    private let cueLabel = NSTextField(labelWithString: "")
    private let bodyLabel = NSTextField(wrappingLabelWithString: "")
    private var isHovered = false
    private var hasCue = false

    private static let bodyFont = NSFont.systemFont(ofSize: 13.5)
    private static let cueFont = NSFont.systemFont(ofSize: 11.5)
    private static let inset: CGFloat = 12
    private static let verticalPadding: CGFloat = 9
    private static let cueSpacing: CGFloat = 3

    init(annotationID: String) {
        self.annotationID = annotationID
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        identifier = NSUserInterfaceItemIdentifier(annotationID)
        setAccessibilityIdentifier(AccessibilityID.marginNoteCard(annotationID))
        setAccessibilityRole(.button)

        cueLabel.font = Self.cueFont
        cueLabel.maximumNumberOfLines = 1
        cueLabel.lineBreakMode = .byTruncatingTail
        cueLabel.isHidden = true
        addSubview(cueLabel)
        bodyLabel.font = Self.bodyFont
        bodyLabel.maximumNumberOfLines = 5
        bodyLabel.cell?.truncatesLastVisibleLine = true
        bodyLabel.isSelectable = false
        addSubview(bodyLabel)
        addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(handleClick)))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        applyColors()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        applyColors()
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { applyColors() }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { applyColors() }
        return resigned
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 || event.keyCode == 36 {
            onOpen?(annotationID, event.modifierFlags.contains(.option))
            return
        }
        super.keyDown(with: event)
    }

    override func updateLayer() {
        applyColors()
    }

    func configure(text: String, cue: String?) {
        if bodyLabel.stringValue != text { bodyLabel.stringValue = text }
        let cleanedCue = cue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        hasCue = !cleanedCue.isEmpty
        cueLabel.stringValue = cleanedCue
        cueLabel.isHidden = !hasCue
        toolTip = text
        setAccessibilityLabel(hasCue ? "\(cleanedCue): \(text)" : text)
        applyColors()
    }

    func preferredHeight(forWidth width: CGFloat) -> CGFloat {
        let textWidth = max(width - Self.inset * 2, 40)
        bodyLabel.preferredMaxLayoutWidth = textWidth
        let measured = bodyLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: textWidth, height: 220)).height
            ?? bodyLabel.sizeThatFits(NSSize(width: textWidth, height: 220)).height
        let cappedBody = min(max(ceil(measured), 16), 92)
        let cueHeight: CGFloat = hasCue ? (14 + Self.cueSpacing) : 0
        return cappedBody + cueHeight + Self.verticalPadding * 2
    }

    override func layout() {
        super.layout()
        let textWidth = max(bounds.width - Self.inset * 2, 0)
        bodyLabel.preferredMaxLayoutWidth = textWidth
        let cueHeight: CGFloat = hasCue ? 14 : 0
        if hasCue {
            cueLabel.frame = NSRect(
                x: Self.inset,
                y: bounds.height - Self.verticalPadding - cueHeight,
                width: textWidth,
                height: cueHeight
            )
            let bodyTop = bounds.height - Self.verticalPadding - cueHeight - Self.cueSpacing
            let bodyHeight = max(bodyTop - Self.verticalPadding, 0)
            bodyLabel.frame = NSRect(x: Self.inset, y: Self.verticalPadding, width: textWidth, height: bodyHeight)
        } else {
            bodyLabel.frame = NSRect(
                x: Self.inset,
                y: Self.verticalPadding,
                width: textWidth,
                height: max(bounds.height - Self.verticalPadding * 2, 0)
            )
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func scrollWheel(with event: NSEvent) {
        if let onScrollWheel {
            onScrollWheel(event)
        } else {
            super.scrollWheel(with: event)
        }
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let lit = isHovered || window?.firstResponder === self
            layer?.backgroundColor = HelpInk.ownFill.cgColor
            layer?.borderWidth = lit ? 1.5 : 0
            layer?.borderColor = HelpInk.ownLine.cgColor
        }
        bodyLabel.textColor = HelpInk.ownText
        cueLabel.textColor = HelpInk.ownMuted
    }

    @objc private func handleClick() {
        let option = NSEvent.modifierFlags.contains(.option) || NSApp.currentEvent?.modifierFlags.contains(.option) == true
        onOpen?(annotationID, option)
    }
}

/// Transparent overlay above `PDFView` and its sibling margin rail: the reader's notes beside
/// their lines, and small squares in the page's own margin.
final class NoteOverlay: NSView {
    var onLayout: (() -> Void)?
    weak var pdfView: PDFView?
    weak var session: ReaderSession?
    weak var railView: MarginRailView?
    /// The help card has the margin, so resting notes step aside until it closes.
    var marginTaken = false {
        didSet {
            guard marginTaken != oldValue else { return }
            railView?.isHidden = marginTaken
            needsLayout = true
        }
    }
    /// The lines of a saved passage on its page, in page space.
    var linesOf: ((Annotation, PDFPage) -> [NSRect])?
    var onPeekEcho: ((NoteEcho, NSView) -> Void)?
    var onHoverEcho: ((PDFPage, [NSRect]) -> Void)?
    /// Help and Read Aloud have the page to themselves.
    var hidesEchoes = false { didSet { if oldValue != hidesEchoes { needsLayout = true } } }
    private var dots: [String: PageMarkView] = [:]
    private var echoMarks: [String: PageMarkView] = [:]
    private var echoLines: [String: [NSRect]] = [:]
    private var shownEchoes: [NoteEcho] = []
    private var cards: [String: MarginNoteCardView] = [:]

    var visibleCardCount: Int { cards.values.filter { !$0.isHidden }.count }
    var visibleDotCount: Int { dots.count }
    var visibleEchoCount: Int { echoMarks.count }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var tag: Int { 77 }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    override func magnify(with event: NSEvent) {
        if let pdfView {
            pdfView.magnify(with: event)
            return
        }
        super.magnify(with: event)
    }

    override func smartMagnify(with event: NSEvent) {
        if let pdfView {
            pdfView.smartMagnify(with: event)
            return
        }
        super.smartMagnify(with: event)
    }

    override func layout() {
        super.layout()
        guard let pdfView, let session, let document = pdfView.document else {
            clearAll()
            return
        }
        let notes = session.annotations.filter(\.hasNote)
        onLayout?()
        // During a jump PDFKit can omit the destination from visiblePages,
        // even when currentPage is already on screen. It may not notify us again.
        var visiblePages = pdfView.visiblePages
        if let current = pdfView.currentPage, !visiblePages.contains(current),
           pdfView.convert(current.bounds(for: pdfView.displayBox), from: current).intersects(pdfView.bounds) {
            visiblePages.append(current)
        }
        let visible = Set(visiblePages.map { document.index(for: $0) + 1 })
        let pdfTrailingX = convert(NSPoint(x: pdfView.bounds.maxX, y: 0), from: pdfView).x
        let rightmostPageMaxX: CGFloat = visiblePages.reduce(0) { acc, page in
            let pageRect = convert(pdfView.convert(page.bounds(for: pdfView.displayBox), from: page), from: pdfView)
            return max(acc, pageRect.maxX)
        }
        let cardColumn = visiblePages.isEmpty ? nil : MarginLayout.pdfCardColumn(
            containerWidth: Double(bounds.width),
            pdfTrailingX: Double(pdfTrailingX),
            rightmostPageMaxX: Double(rightmostPageMaxX),
            showMarginNotes: session.showMarginNotes && !marginTaken
        )

        struct PendingCard {
            let item: Annotation
            let card: MarginNoteCardView
            let body: String
            let topY: Double
            let baseCue: String?
        }

        var pendingCards: [PendingCard] = []
        var dotSlots: [(id: String, y: Double)] = []
        var dotX: [String: CGFloat] = [:]
        var placedDotIDs = Set<String>()
        var placedCardIDs = Set<String>()

        for item in notes {
            guard let pageNumber = item.page, visible.contains(pageNumber), let page = document.page(at: pageNumber - 1) else { continue }
            let pageRect = convert(pdfView.convert(page.bounds(for: pdfView.displayBox), from: page), from: pdfView)
            let lines = linesOf?(item, page) ?? []
            let passage = lines.first.map { convert(pdfView.convert($0, from: page), from: pdfView) } ?? pageRect
            let text = NoteText(item.body)
            let trimmedBody = text.words.trimmingCharacters(in: .whitespacesAndNewlines)

            if cardColumn != nil, !trimmedBody.isEmpty {
                let card = cards[item.id] ?? makeCard(item)
                card.isHidden = session.learning.concealsMarginNote(item)
                cards[item.id] = card
                let baseCue = Self.baseCue(for: item, twoPages: session.twoPages)
                pendingCards.append(PendingCard(item: item, card: card, body: trimmedBody, topY: Double(passage.maxY), baseCue: baseCue))
                placedCardIDs.insert(item.id)
            } else {
                let conceal = trimmedBody.isEmpty || session.learning.concealsMarginNote(item)
                let label = conceal ? "Your note" : "Your note: \(trimmedBody)"
                let dot = dots[item.id] ?? makeDot(item, label: label)
                if dot.toolTip != label {
                    dot.toolTip = label
                    dot.setAccessibilityLabel(label)
                }
                dots[item.id] = dot
                dot.quiet = !lines.isEmpty && (item.highlight != nil || HelpSize.of(item.quote) != .argument)
                dotX[item.id] = max(passage.minX - 24, pageRect.minX + 2)
                dotSlots.append((id: item.id, y: Double(min(passage.midY, pageRect.maxY - 16) - PageMarkView.side / 2)))
                placedDotIDs.insert(item.id)
            }
        }

        // Remove stale views for notes that were deleted, scrolled off visible pages, or switched mode.
        for (id, view) in dots where !placedDotIDs.contains(id) {
            view.removeFromSuperview()
            dots[id] = nil
        }
        for (id, view) in cards where !placedCardIDs.contains(id) {
            view.removeFromSuperview()
            cards[id] = nil
        }

        // Two notes on one line stack instead of covering each other.
        for placed in MarginLayout.stack(dotSlots, height: Double(PageMarkView.side), gap: 0) {
            dots[placed.id]?.frame.origin = NSPoint(x: dotX[placed.id] ?? 0, y: placed.y)
        }
        layoutEchoes(visible, in: document, pdfView: pdfView, session: session)

        if let column = cardColumn, !pendingCards.isEmpty {
            let width = CGFloat(column.width)
            // Pass 1: measure with base cue and detect entries displaced downward by stacking.
            var heights: [String: CGFloat] = [:]
            var firstSlots: [MarginSlot] = []
            for entry in pendingCards {
                entry.card.configure(text: entry.body, cue: entry.baseCue)
                let height = entry.card.preferredHeight(forWidth: width)
                heights[entry.item.id] = height
                firstSlots.append(MarginSlot(id: entry.item.id, topY: entry.topY, height: Double(height)))
            }
            let firstPlaced = MarginLayout.stackEditorial(firstSlots, gap: 10)
            let displacedIDs = Set(firstPlaced.filter(\.displaced).map(\.id))

            // Pass 2: displaced notes gain a 1-line muted quote cue so the passage link stays unmistakable.
            var needsSecondPass = false
            var secondSlots: [MarginSlot] = []
            for entry in pendingCards {
                if displacedIDs.contains(entry.item.id), entry.baseCue == nil,
                   let cue = Self.displacedCue(for: entry.item) {
                    entry.card.configure(text: entry.body, cue: cue)
                    let height = entry.card.preferredHeight(forWidth: width)
                    heights[entry.item.id] = height
                    secondSlots.append(MarginSlot(id: entry.item.id, topY: entry.topY, height: Double(height)))
                    needsSecondPass = true
                } else {
                    secondSlots.append(MarginSlot(id: entry.item.id, topY: entry.topY, height: Double(heights[entry.item.id] ?? 32)))
                }
            }
            let finalPlaced = needsSecondPass ? MarginLayout.stackEditorial(secondSlots, gap: 10) : firstPlaced
            for placed in finalPlaced {
                guard let card = cards[placed.id] else { continue }
                let height = heights[placed.id] ?? 32
                card.frame = NSRect(x: CGFloat(column.x), y: CGFloat(placed.y), width: width, height: height)
            }
        }

    }

    private func layoutEchoes(_ visible: Set<Int>, in document: PDFDocument, pdfView: PDFView, session: ReaderSession) {
        if session.echoes != shownEchoes {
            shownEchoes = session.echoes
            echoLines = [:]
            for view in echoMarks.values { view.removeFromSuperview() }
            echoMarks = [:]
        }
        var placed = Set<String>()
        for echo in shownEchoes where !hidesEchoes && visible.contains(echo.place) {
            guard let page = document.page(at: echo.place - 1) else { continue }
            let lines = echoLines[echo.id] ?? PDFStoredRects.lines(of: echo.quote, on: page)
            echoLines[echo.id] = lines
            guard let first = lines.first else { continue }
            let mark = echoMarks[echo.id] ?? makeEcho(echo, page: page)
            echoMarks[echo.id] = mark
            // Beside the line the sentence starts on, never on its words.
            let whole = page.selectionForLine(at: NSPoint(x: first.midX, y: first.midY))?.bounds(for: page) ?? first
            let line = convert(pdfView.convert(first.union(whole), from: page), from: pdfView)
            mark.frame.origin = NSPoint(x: max(line.minX - 26, 0), y: line.midY - PageMarkView.side / 2)
            placed.insert(echo.id)
        }
        for (id, view) in echoMarks where !placed.contains(id) {
            view.removeFromSuperview()
            echoMarks[id] = nil
        }
    }

    private func makeEcho(_ echo: NoteEcho, page: PDFPage) -> PageMarkView {
        let mark = PageMarkView(id: echo.id, hollow: true, label: echo.label(from: session?.fingerprint ?? ""))
        mark.onOpen = { [weak self] view, _ in self?.onPeekEcho?(echo, view) }
        mark.onHover = { [weak self, weak page] inside in
            guard let self, let page else { return }
            self.onHoverEcho?(page, inside ? self.echoLines[echo.id] ?? [] : [])
        }
        addSubview(mark)
        return mark
    }

    private static func baseCue(for item: Annotation, twoPages: Bool) -> String? {
        var parts: [String] = []
        if twoPages, let page = item.page {
            parts.append("p. \(page)")
        }
        if item.ai {
            parts.append("AI")
        }
        if twoPages {
            let trimmedQuote = item.quote.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedQuote.isEmpty {
                parts.append("“\(trimmedQuote)”")
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func displacedCue(for item: Annotation) -> String? {
        let trimmedQuote = item.quote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuote.isEmpty else { return nil }
        return "“\(trimmedQuote)”"
    }

    private func clearAll() {
        for view in Array(dots.values) + Array(echoMarks.values) { view.removeFromSuperview() }
        dots.removeAll()
        echoMarks.removeAll()
        for view in cards.values { view.removeFromSuperview() }
        cards.removeAll()
    }

    private func makeDot(_ item: Annotation, label: String) -> PageMarkView {
        let id = item.id
        let dot = PageMarkView(id: id, hollow: false, label: label)
        dot.onOpen = { [weak self] _, option in self?.openAnnotation(id: id, option: option) }
        addSubview(dot)
        return dot
    }

    private func makeCard(_ item: Annotation) -> MarginNoteCardView {
        let card = MarginNoteCardView(annotationID: item.id)
        card.onOpen = { [weak self] id, option in
            self?.openAnnotation(id: id, option: option)
        }
        card.onScrollWheel = { [weak self] event in
            PDFScrollForwarder.forward(event, to: self?.pdfView)
        }
        addSubview(card)
        return card
    }

    private func openAnnotation(id: String, option: Bool) {
        if option {
            (window?.windowController as? ReaderWindowController)?.openInPane(id: id)
            return
        }
        session?.lastAnnotationHit = id
        if let pdfView, let window = window?.windowController as? ReaderWindowController,
           window.notePopover.toggleOff(id: id, in: pdfView) { return }
        session?.openAnnotation(id)
    }
}

extension NoteEcho {
    func label(from here: String) -> String {
        "You wrote about this in \(note.fingerprint == here ? "this book" : note.bookTitle)"
    }
}
