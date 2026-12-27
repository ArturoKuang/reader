import AppKit
import PDFKit

/// Paints the Read Aloud sentence and spoken word above a `PDFView`.
///
/// The rects live in page space, so scrolling, zooming, and resizing only
/// re-project them. Nothing here touches `PDFPage.annotations`, so the user's
/// highlights never move or flicker while the voice reads. Hits fall through.
///
/// PDF pages always render light (Reader does not invert them), so this uses
/// the "PDF (Light Page)" tokens from SPEC.md Part 2 §3, an indigo that none of
/// the six highlight swatches or the selection blue share.
final class PDFTTSOverlay: NSView {
    struct Highlight {
        var page: PDFPage
        /// One rect per line, in `page` coordinates.
        var sentence: [NSRect]
        var word: [NSRect]
        /// A word is being spoken, even if PDFKit gave no rects for it.
        var expectsWord: Bool
    }

    weak var pdfView: PDFView?
    var highlight: Highlight? {
        didSet { needsDisplay = true }
    }
    var spotlightEnabled = false {
        didSet { needsDisplay = true }
    }

    private let sentenceFill = NSColor(srgbRed: 55 / 255, green: 53 / 255, blue: 47 / 255, alpha: 0.08)
    private let wordFill = NSColor(srgbRed: 55 / 255, green: 53 / 255, blue: 47 / 255, alpha: 0.20)
    private let spotlightVeil = NSColor(srgbRed: 15 / 255, green: 18 / 255, blue: 30 / 255, alpha: 0.28)
    private let cornerRadius: CGFloat = 3

    override init(frame: NSRect) {
        super.init(frame: frame)
        // Invalidation stops at the bounds, so anything drawn outside them would stay.
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Where the rects sit in this view, for scroll targeting.
    func viewRects(_ pageRects: [NSRect], on page: PDFPage) -> [NSRect] {
        guard let pdfView else { return [] }
        return pageRects.map { convert(pdfView.convert($0, from: page), from: pdfView) }
    }

    override func draw(_ dirtyRect: NSRect) {
        // A page that is off screen still converts to view coordinates, on top of the one shown.
        guard let highlight, let pdfView, pdfView.visiblePages.contains(highlight.page) else { return }
        let sentenceRects = viewRects(highlight.sentence, on: highlight.page)
        if spotlightEnabled, !sentenceRects.isEmpty {
            let minY = sentenceRects.map(\.minY).min() ?? 0
            let maxY = sentenceRects.map(\.maxY).max() ?? 0
            let pad: CGFloat = 14
            let bandTop = max(bounds.minY, minY - pad)
            let bandBottom = min(bounds.maxY, maxY + pad)
            spotlightVeil.setFill()
            if bandTop > bounds.minY {
                let topRect = NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bandTop - bounds.minY)
                if topRect.intersects(dirtyRect) { topRect.fill() }
            }
            if bandBottom < bounds.maxY {
                let bottomRect = NSRect(x: bounds.minX, y: bandBottom, width: bounds.width, height: bounds.maxY - bandBottom)
                if bottomRect.intersects(dirtyRect) { bottomRect.fill() }
            }
        }
        sentenceFill.setFill()
        for rect in sentenceRects where rect.intersects(dirtyRect) {
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        }
        for rect in viewRects(highlight.word, on: highlight.page) where rect.intersects(dirtyRect) {
            wordFill.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        }
    }
}
