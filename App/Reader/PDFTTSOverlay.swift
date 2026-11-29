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

    private let sentenceFill = NSColor(srgbRed: 67 / 255, green: 83 / 255, blue: 1, alpha: 0.10)
    private let wordFill = NSColor(srgbRed: 67 / 255, green: 83 / 255, blue: 1, alpha: 0.28)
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
        sentenceFill.setFill()
        for rect in viewRects(highlight.sentence, on: highlight.page) where rect.intersects(dirtyRect) {
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        }
        for rect in viewRects(highlight.word, on: highlight.page) where rect.intersects(dirtyRect) {
            wordFill.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        }
    }
}
