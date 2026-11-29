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

/// Transparent overlay above `PDFView` that draws clickable note margin glyphs and optional cards.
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
            return pdfView.convert(PDFStoredRects.pageRect(stored), from: page)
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
