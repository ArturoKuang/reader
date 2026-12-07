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

/// Background container behind `PDFView` and `NoteOverlay` so any reserved margin gutter
/// dynamically matches `NSColor.windowBackgroundColor` across light and dark appearance switches.
final class MarginContainerView: NSView {
    weak var scrollTarget: NSView?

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

    override func scrollWheel(with event: NSEvent) {
        if let scrollTarget {
            scrollTarget.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

/// Editorial margin card rendered beside an annotated PDF passage when "Show Notes in Margin" is on.
final class MarginNoteCardView: NSView {
    let annotationID: String
    var onOpen: ((String, Bool) -> Void)?
    var onScrollWheel: ((NSEvent) -> Void)?

    private let accentBar = NSView()
    private let label = NSTextField(wrappingLabelWithString: "")
    private var colorIndex = 1

    init(annotationID: String) {
        self.annotationID = annotationID
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 0.5
        layer?.masksToBounds = true
        identifier = NSUserInterfaceItemIdentifier(annotationID)
        setAccessibilityIdentifier("margin-note-card-\(annotationID)")
        setAccessibilityRole(.button)

        accentBar.wantsLayer = true
        addSubview(accentBar)

        label.font = .systemFont(ofSize: 11.5)
        label.textColor = .labelColor
        label.maximumNumberOfLines = 4
        label.lineBreakMode = .byWordWrapping
        label.cell?.wraps = true
        label.cell?.isScrollable = false
        label.cell?.truncatesLastVisibleLine = true
        label.drawsBackground = false
        label.isBezeled = false
        label.isEditable = false
        label.isSelectable = false
        addSubview(label)

        let click = NSClickGestureRecognizer(target: self, action: #selector(handleClick))
        addGestureRecognizer(click)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        applyColors()
    }

    func configure(text: String, color: Int) {
        if label.stringValue != text {
            label.stringValue = text
        }
        toolTip = text
        setAccessibilityLabel(text)
        colorIndex = color
        applyColors()
    }

    func preferredHeight(forWidth width: CGFloat) -> CGFloat {
        let textWidth = max(width - 18, 40)
        label.preferredMaxLayoutWidth = textWidth
        let measured = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: textWidth, height: 200)).height
            ?? label.sizeThatFits(NSSize(width: textWidth, height: 200)).height
        return min(max(ceil(measured) + 12, 28), 78)
    }

    override func layout() {
        super.layout()
        let textWidth = max(bounds.width - 18, 0)
        label.preferredMaxLayoutWidth = textWidth
        accentBar.frame = NSRect(x: 0, y: 0, width: 3, height: bounds.height)
        label.frame = NSRect(x: 10, y: 6, width: textWidth, height: max(bounds.height - 12, 0))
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
        layer?.backgroundColor = tint.withAlphaComponent(dark ? 0.22 : 0.13).cgColor
        layer?.borderColor = tint.withAlphaComponent(dark ? 0.42 : 0.30).cgColor
        accentBar.layer?.backgroundColor = tint.cgColor
    }

    @objc private func handleClick() {
        let option = NSEvent.modifierFlags.contains(.option) || NSApp.currentEvent?.modifierFlags.contains(.option) == true
        onOpen?(annotationID, option)
    }
}

/// Transparent overlay above `PDFView` and its margin gutter that draws clickable note glyphs and cards.
final class NoteOverlay: NSView {
    weak var pdfView: PDFView?
    weak var session: ReaderSession?
    private var glyphs: [String: NSImageView] = [:]
    private static let glyphSide: CGFloat = 20
    private var cards: [String: MarginNoteCardView] = [:]

    var visibleCardCount: Int { cards.count }
    var visibleGlyphCount: Int { glyphs.count }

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

    override func layout() {
        super.layout()
        guard let pdfView, let session, let document = pdfView.document else {
            clearAll()
            return
        }
        let notes = session.annotations.filter(\.hasNote)
        let visiblePages = pdfView.visiblePages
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

        var cardSlots: [MarginSlot] = []
        var cardHeights: [String: CGFloat] = [:]
        var glyphSlots: [(id: String, y: Double)] = []
        var glyphX: [String: CGFloat] = [:]
        var placedGlyphIDs = Set<String>()
        var placedCardIDs = Set<String>()

        for item in notes {
            guard let pageNumber = item.page, visible.contains(pageNumber), let page = document.page(at: pageNumber - 1) else { continue }
            let pageRect = convert(pdfView.convert(page.bounds(for: pdfView.displayBox), from: page), from: pdfView)
            let passage = rect(for: item, on: page, pdfView: pdfView).map { convert($0, from: pdfView) } ?? pageRect
            let trimmedBody = item.body.trimmingCharacters(in: .whitespacesAndNewlines)

            if let column = cardColumn, !trimmedBody.isEmpty {
                let card = cards[item.id] ?? makeCard(item)
                cards[item.id] = card
                card.configure(text: trimmedBody, color: item.color)
                let width = CGFloat(column.width)
                let height = card.preferredHeight(forWidth: width)
                cardHeights[item.id] = height
                cardSlots.append(MarginSlot(id: item.id, topY: Double(passage.maxY), height: Double(height)))
                placedCardIDs.insert(item.id)
            } else {
                let glyph = glyphs[item.id] ?? makeGlyph(item)
                glyphs[item.id] = glyph
                // A recolor reuses the glyph, so its tint follows the highlight.
                style(glyph, color: item.color)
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
        if let column = cardColumn {
            for placed in MarginLayout.stackVariable(cardSlots, gap: 6) {
                guard let card = cards[placed.id] else { continue }
                let height = cardHeights[placed.id] ?? 44
                card.frame = NSRect(x: CGFloat(column.x), y: CGFloat(placed.y), width: CGFloat(column.width), height: height)
            }
        }
    }

    private func clearAll() {
        for view in glyphs.values { view.removeFromSuperview() }
        glyphs.removeAll()
        for view in cards.values { view.removeFromSuperview() }
        cards.removeAll()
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

    private func makeCard(_ item: Annotation) -> MarginNoteCardView {
        let card = MarginNoteCardView(annotationID: item.id)
        card.onOpen = { [weak self] id, option in
            self?.openAnnotation(id: id, option: option)
        }
        card.onScrollWheel = { [weak self] event in
            self?.forwardScrollWheel(event)
        }
        addSubview(card)
        return card
    }

    private func forwardScrollWheel(_ event: NSEvent) {
        guard let pdfView else { return }
        if let scroll = Self.scrollView(in: pdfView) {
            scroll.scrollWheel(with: event)
        } else {
            pdfView.scrollWheel(with: event)
        }
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for subview in view.subviews {
            if let found = scrollView(in: subview) { return found }
        }
        return nil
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
        session?.openAnnotation(id)
    }

    @objc private func open(_ sender: NSClickGestureRecognizer) {
        guard let id = (sender.view as? NSImageView)?.identifier?.rawValue else { return }
        let option = NSEvent.modifierFlags.contains(.option) || NSApp.currentEvent?.modifierFlags.contains(.option) == true
        openAnnotation(id: id, option: option)
    }
}
