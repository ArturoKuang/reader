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

    /// Line rects in page space for `quote` on `page`, used when an annotation has no stored rects.
    static func lineRects(forQuote quote: String, on page: PDFPage) -> [[Double]] {
        guard !quote.isEmpty, let string = page.string, let range = string.range(of: quote) else { return [] }
        let nsRange = NSRange(range, in: string)
        guard let selection = page.selection(for: nsRange) else { return [] }
        return selection.selectionsByLine().map { line in
            let bounds = line.bounds(for: page)
            return [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY]
        }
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

/// Sibling rail to the right of `PDFView` that draws the 0.5pt editorial hairline divider,
/// renders the quiet empty-page caption when no notes appear on screen, and forwards
/// trackpad/wheel scrolls safely into `PDFView`'s scroll view.
final class MarginRailView: NSView {
    weak var pdfView: PDFView?
    private let divider = NSView()
    private let emptyTitle = NSTextField(wrappingLabelWithString: "")
    private let emptyDetail = NSTextField(wrappingLabelWithString: "")
    private(set) var railState: MarginRailState = .off

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        divider.wantsLayer = true
        addSubview(divider)

        emptyTitle.font = .systemFont(ofSize: 11.5, weight: .medium)
        emptyTitle.textColor = .tertiaryLabelColor
        emptyTitle.maximumNumberOfLines = 2
        emptyTitle.lineBreakMode = .byWordWrapping
        emptyTitle.drawsBackground = false
        emptyTitle.isBezeled = false
        emptyTitle.isEditable = false
        emptyTitle.isSelectable = false
        emptyTitle.isHidden = true
        emptyTitle.setAccessibilityIdentifier(AccessibilityID.marginRailEmptyTitle)
        addSubview(emptyTitle)

        emptyDetail.font = .systemFont(ofSize: 11)
        emptyDetail.textColor = .tertiaryLabelColor
        emptyDetail.maximumNumberOfLines = 3
        emptyDetail.lineBreakMode = .byWordWrapping
        emptyDetail.drawsBackground = false
        emptyDetail.isBezeled = false
        emptyDetail.isEditable = false
        emptyDetail.isSelectable = false
        emptyDetail.isHidden = true
        addSubview(emptyDetail)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        divider.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.55).cgColor
    }

    func apply(state: MarginRailState) {
        railState = state
        if let copy = state.emptyCopy {
            emptyTitle.stringValue = copy.title
            emptyTitle.isHidden = false
            if let detail = copy.detail, !detail.isEmpty {
                emptyDetail.stringValue = detail
                emptyDetail.isHidden = false
            } else {
                emptyDetail.stringValue = ""
                emptyDetail.isHidden = true
            }
        } else {
            emptyTitle.isHidden = true
            emptyDetail.isHidden = true
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let showHairline = bounds.width > 1
        divider.isHidden = !showHairline
        divider.frame = NSRect(x: 0, y: 0, width: 0.5, height: bounds.height)
        guard !emptyTitle.isHidden, bounds.width > 40 else { return }
        let insetX: CGFloat = 16
        let contentWidth = max(bounds.width - insetX - 12, 40)
        emptyTitle.preferredMaxLayoutWidth = contentWidth
        let titleHeight = ceil(emptyTitle.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: contentWidth, height: 60)).height ?? 16)
        let topY = bounds.height - 20
        emptyTitle.frame = NSRect(x: insetX, y: topY - titleHeight, width: contentWidth, height: titleHeight)
        if !emptyDetail.isHidden {
            emptyDetail.preferredMaxLayoutWidth = contentWidth
            let detailHeight = ceil(emptyDetail.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: contentWidth, height: 80)).height ?? 15)
            emptyDetail.frame = NSRect(x: insetX, y: topY - titleHeight - 4 - detailHeight, width: contentWidth, height: detailHeight)
        }
    }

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

/// Flat editorial marginalia entry ("Editorial Margin Scholar"):
/// 2pt highlight-color left rule, unboxed crisp prose at rest, subtle hover/focus wash,
/// optional 1-line muted quote/page cue when displaced or in two-page mode, and keyboard support.
final class MarginNoteCardView: NSView {
    let annotationID: String
    var onOpen: ((String, Bool) -> Void)?
    var onScrollWheel: ((NSEvent) -> Void)?

    private let ruleBar = NSView()
    private let cueLabel = NSTextField(labelWithString: "")
    private let bodyLabel = NSTextField(wrappingLabelWithString: "")
    private var colorIndex = 1
    private var isHovered = false
    private var hasCue = false

    private static let bodyFont = NSFont.systemFont(ofSize: 12)
    private static let cueFont = NSFont.systemFont(ofSize: 10.5)
    private static let leftInset: CGFloat = 10
    private static let rightInset: CGFloat = 6
    private static let verticalPadding: CGFloat = 5
    private static let cueSpacing: CGFloat = 3

    init(annotationID: String) {
        self.annotationID = annotationID
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.masksToBounds = true
        identifier = NSUserInterfaceItemIdentifier(annotationID)
        setAccessibilityIdentifier(AccessibilityID.marginNoteCard(annotationID))
        setAccessibilityRole(.button)

        ruleBar.wantsLayer = true
        ruleBar.layer?.cornerRadius = 1
        addSubview(ruleBar)

        cueLabel.font = Self.cueFont
        cueLabel.textColor = .secondaryLabelColor
        cueLabel.maximumNumberOfLines = 1
        cueLabel.lineBreakMode = .byTruncatingTail
        cueLabel.drawsBackground = false
        cueLabel.isBezeled = false
        cueLabel.isEditable = false
        cueLabel.isSelectable = false
        cueLabel.isHidden = true
        addSubview(cueLabel)

        bodyLabel.font = Self.bodyFont
        bodyLabel.textColor = .labelColor
        bodyLabel.maximumNumberOfLines = 5
        bodyLabel.lineBreakMode = .byWordWrapping
        bodyLabel.cell?.wraps = true
        bodyLabel.cell?.isScrollable = false
        bodyLabel.cell?.truncatesLastVisibleLine = true
        bodyLabel.drawsBackground = false
        bodyLabel.isBezeled = false
        bodyLabel.isEditable = false
        bodyLabel.isSelectable = false
        addSubview(bodyLabel)

        let click = NSClickGestureRecognizer(target: self, action: #selector(handleClick))
        addGestureRecognizer(click)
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

    func configure(text: String, cue: String?, color: Int) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2.5
        paragraph.lineBreakMode = .byWordWrapping
        let attributed = NSAttributedString(
            string: text,
            attributes: [
                .font: Self.bodyFont,
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: paragraph,
            ]
        )
        if bodyLabel.attributedStringValue != attributed {
            bodyLabel.attributedStringValue = attributed
        }
        let cleanedCue = cue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        hasCue = !cleanedCue.isEmpty
        cueLabel.stringValue = cleanedCue
        cueLabel.isHidden = !hasCue
        toolTip = text
        setAccessibilityLabel(hasCue ? "\(cleanedCue): \(text)" : text)
        colorIndex = color
        applyColors()
    }

    func preferredHeight(forWidth width: CGFloat) -> CGFloat {
        let textWidth = max(width - Self.leftInset - Self.rightInset, 40)
        bodyLabel.preferredMaxLayoutWidth = textWidth
        let measured = bodyLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: textWidth, height: 220)).height
            ?? bodyLabel.sizeThatFits(NSSize(width: textWidth, height: 220)).height
        let cappedBody = min(max(ceil(measured), 16), 92)
        let cueHeight: CGFloat = hasCue ? (14 + Self.cueSpacing) : 0
        return cappedBody + cueHeight + Self.verticalPadding * 2
    }

    override func layout() {
        super.layout()
        let textWidth = max(bounds.width - Self.leftInset - Self.rightInset, 0)
        bodyLabel.preferredMaxLayoutWidth = textWidth
        ruleBar.frame = NSRect(x: 0, y: 3, width: 2, height: max(bounds.height - 6, 4))
        let cueHeight: CGFloat = hasCue ? 14 : 0
        if hasCue {
            cueLabel.frame = NSRect(
                x: Self.leftInset,
                y: bounds.height - Self.verticalPadding - cueHeight,
                width: textWidth,
                height: cueHeight
            )
            let bodyTop = bounds.height - Self.verticalPadding - cueHeight - Self.cueSpacing
            let bodyHeight = max(bodyTop - Self.verticalPadding, 0)
            bodyLabel.frame = NSRect(x: Self.leftInset, y: Self.verticalPadding, width: textWidth, height: bodyHeight)
        } else {
            bodyLabel.frame = NSRect(
                x: Self.leftInset,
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
        let tint = ReaderColor.nsColor(colorIndex)
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let focused = window?.firstResponder === self
        if focused {
            layer?.backgroundColor = tint.withAlphaComponent(dark ? 0.16 : 0.12).cgColor
            layer?.borderWidth = 1
            layer?.borderColor = tint.withAlphaComponent(0.75).cgColor
        } else if isHovered {
            layer?.backgroundColor = tint.withAlphaComponent(dark ? 0.12 : 0.08).cgColor
            layer?.borderWidth = 0
            layer?.borderColor = nil
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.borderWidth = 0
            layer?.borderColor = nil
        }
        ruleBar.layer?.backgroundColor = tint.withAlphaComponent(isHovered || focused ? 1.0 : 0.85).cgColor
    }

    @objc private func handleClick() {
        let option = NSEvent.modifierFlags.contains(.option) || NSApp.currentEvent?.modifierFlags.contains(.option) == true
        onOpen?(annotationID, option)
    }
}

/// Transparent overlay above `PDFView` and its sibling margin rail that draws clickable note glyphs
/// and flat editorial marginalia entries.
final class NoteOverlay: NSView {
    var onLayout: (() -> Void)?
    weak var pdfView: PDFView?
    weak var session: ReaderSession?
    weak var railView: MarginRailView?
    private var glyphs: [String: NSImageView] = [:]
    private static let glyphSide: CGFloat = 20
    private var cards: [String: MarginNoteCardView] = [:]

    var visibleCardCount: Int { cards.count }
    var visibleGlyphCount: Int { glyphs.count }
    private(set) var currentRailState: MarginRailState = .off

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
            updateRailState(.off)
            return
        }
        let notes = session.annotations.filter(\.hasNote)
        onLayout?()
        let nonEmptyBookNotes = notes.filter { !$0.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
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
            showMarginNotes: session.showMarginNotes
        )

        struct PendingCard {
            let item: Annotation
            let card: MarginNoteCardView
            let body: String
            let topY: Double
            let baseCue: String?
        }

        var pendingCards: [PendingCard] = []
        var glyphSlots: [(id: String, y: Double)] = []
        var glyphX: [String: CGFloat] = [:]
        var placedGlyphIDs = Set<String>()
        var placedCardIDs = Set<String>()

        for item in notes {
            guard let pageNumber = item.page, visible.contains(pageNumber), let page = document.page(at: pageNumber - 1) else { continue }
            let pageRect = convert(pdfView.convert(page.bounds(for: pdfView.displayBox), from: page), from: pdfView)
            let passage = rect(for: item, on: page, pdfView: pdfView).map { convert($0, from: pdfView) } ?? pageRect
            let trimmedBody = item.body.trimmingCharacters(in: .whitespacesAndNewlines)

            if cardColumn != nil, !trimmedBody.isEmpty {
                let card = cards[item.id] ?? makeCard(item)
                cards[item.id] = card
                let baseCue = Self.baseCue(for: item, twoPages: session.twoPages)
                pendingCards.append(PendingCard(item: item, card: card, body: trimmedBody, topY: Double(passage.maxY), baseCue: baseCue))
                placedCardIDs.insert(item.id)
            } else {
                let glyph = glyphs[item.id] ?? makeGlyph(item)
                glyphs[item.id] = glyph
                // Re-resolve the palette after an appearance change.
                style(glyph)
                let margin = pdfTrailingX - pageRect.maxX
                if margin < 18 {
                    let pageBounds = page.bounds(for: pdfView.displayBox)
                    let marker = NSRect(x: pageBounds.maxX - 16, y: pageBounds.midY, width: 14, height: 14)
                    let convertedX = convert(pdfView.convert(marker, from: page), from: pdfView).minX
                    glyphX[item.id] = min(convertedX, pdfTrailingX - Self.glyphSide - 2)
                } else {
                    glyphX[item.id] = min(pageRect.maxX + 4, bounds.maxX - Self.glyphSide - 4)
                }
                glyphSlots.append((id: item.id, y: Double(passage.maxY - Self.glyphSide)))
                glyph.toolTip = trimmedBody.split(whereSeparator: \.isNewline).first.map(String.init) ?? item.quote
                placedGlyphIDs.insert(item.id)
            }
        }

        // Remove stale views for notes that were deleted, scrolled off visible pages, or switched mode.
        for (id, view) in glyphs where !placedGlyphIDs.contains(id) {
            view.removeFromSuperview()
            glyphs[id] = nil
        }
        for (id, view) in cards where !placedCardIDs.contains(id) {
            view.removeFromSuperview()
            cards[id] = nil
        }

        // Two notes on one line stack instead of covering each other.
        for placed in MarginLayout.stack(glyphSlots, height: Double(Self.glyphSide), gap: 2) {
            glyphs[placed.id]?.frame = NSRect(x: glyphX[placed.id] ?? 0, y: placed.y, width: Self.glyphSide, height: Self.glyphSide)
        }

        if let column = cardColumn, !pendingCards.isEmpty {
            let width = CGFloat(column.width)
            // Pass 1: measure with base cue and detect entries displaced downward by stacking.
            var heights: [String: CGFloat] = [:]
            var firstSlots: [MarginSlot] = []
            for entry in pendingCards {
                entry.card.configure(text: entry.body, cue: entry.baseCue, color: entry.item.color)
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
                    entry.card.configure(text: entry.body, cue: cue, color: entry.item.color)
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

        let currentPage = pdfView.currentPage.map { document.index(for: $0) + 1 }
        let state = MarginLayout.railState(
            showMarginNotes: session.showMarginNotes,
            hasRoom: cardColumn != nil,
            visibleNoteCount: placedCardIDs.count,
            bookNoteCount: nonEmptyBookNotes.count,
            currentPage: currentPage
        )
        updateRailState(state)
    }

    private func updateRailState(_ state: MarginRailState) {
        currentRailState = state
        railView?.apply(state: state)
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
        for view in glyphs.values { view.removeFromSuperview() }
        glyphs.removeAll()
        for view in cards.values { view.removeFromSuperview() }
        cards.removeAll()
    }

    private func makeGlyph(_ item: Annotation) -> NSImageView {
        let image = NSImageView()
        image.image = NSImage(systemSymbolName: "pencil", accessibilityDescription: "Note")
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

    private func style(_ glyph: NSImageView) {
        let palette = ReaderCardPalette.note
        glyph.contentTintColor = palette.ink
        glyph.layer?.backgroundColor = palette.surface.cgColor
        glyph.layer?.borderColor = palette.rule.cgColor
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

    private func rect(for item: Annotation, on page: PDFPage, pdfView: PDFView) -> NSRect? {
        if let stored = item.rects.first, stored.count >= 4 {
            return pdfView.convert(PDFStoredRects.pageRect(stored), from: page)
        }
        guard let string = page.string, let range = string.range(of: item.quote), let selection = page.selection(for: NSRange(range, in: string)) else { return nil }
        return pdfView.convert(selection.bounds(for: page), from: page)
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

    @objc private func open(_ sender: NSClickGestureRecognizer) {
        guard let id = (sender.view as? NSImageView)?.identifier?.rawValue else { return }
        let option = NSEvent.modifierFlags.contains(.option) || NSApp.currentEvent?.modifierFlags.contains(.option) == true
        openAnnotation(id: id, option: option)
    }
}
