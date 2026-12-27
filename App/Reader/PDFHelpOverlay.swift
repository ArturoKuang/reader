import AppKit
import PDFKit
import ReaderCore

/// Where the passage is on its pages, and where each part of the explanation belongs.
struct PDFHelp {
    struct Line {
        var page: PDFPage
        var rect: NSRect
        /// Where this line of text ends, past the passage.
        var end: CGFloat
        /// Where the lines of the passage's column begin.
        var column: CGFloat
    }

    var lines: [Line]
    /// The passage in each page's own text.
    var spans: [(page: PDFPage, range: NSRange)]
    var onMove: (HelpPlace?) -> Void
}

/// Draws the lit phrase and the step numbers over the page. It lives in page space, like the
/// Read Aloud highlight, and never touches the file's annotations.
final class PDFHelpOverlay: NSView {
    struct Mark {
        /// One entry per line of the phrase.
        var rects: [(page: PDFPage, rect: NSRect)]
        var number: Int?
        var column: CGFloat
    }

    weak var pdfView: PDFView?
    var marks: [Mark] = [] { didSet { needsDisplay = true } }
    var lit: Int? { didSet { if lit != oldValue { needsDisplay = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // Pages stay white in dark mode, so these are the light colors.
    private static let red = NSColor(srgbRed: 0xc9 / 255, green: 0x3d / 255, blue: 0x28 / 255, alpha: 1)

    override func draw(_ dirtyRect: NSRect) {
        guard let pdfView, !marks.isEmpty else { return }
        func place(_ item: (page: PDFPage, rect: NSRect)) -> NSRect? {
            pdfView.shows(item.page) ? convert(pdfView.convert(item.rect, from: item.page), from: pdfView) : nil
        }
        if let lit, marks.indices.contains(lit) {
            Self.red.withAlphaComponent(0.13).setFill()
            for rect in marks[lit].rects.compactMap(place) {
                NSBezierPath(roundedRect: rect.insetBy(dx: -1, dy: -1), xRadius: 3, yRadius: 3).fill()
            }
        }
        var badges: [(number: Int, box: NSRect)] = []
        for mark in marks {
            guard let number = mark.number, let first = mark.rects.first, let line = place(first) else { continue }
            let column = convert(pdfView.convert(NSPoint(x: mark.column, y: first.rect.midY), from: first.page), from: pdfView).x
            // A step that starts partway along a line gets a small tick where it begins.
            if line.minX - column > line.height * 1.2 {
                Self.red.setFill()
                NSBezierPath(roundedRect: NSRect(x: line.minX - 2.5, y: line.minY + line.height * 0.12, width: 2, height: line.height * 0.76), xRadius: 1, yRadius: 1).fill()
            }
            let badge = NSRect(x: max(column - 23, 2), y: line.midY - 8, width: 16, height: 16)
            // Steps that share a line stand side by side in the margin, never on the words.
            for index in badges.indices where abs(badges[index].box.midY - badge.midY) < 12 { badges[index].box.origin.x -= 18 }
            badges.append((number, badge))
        }
        for (number, badge) in badges {
            Self.red.setFill()
            NSBezierPath(ovalIn: badge).fill()
            let text = NSAttributedString(string: "\(number)", attributes: [.font: NSFont.systemFont(ofSize: 10.5, weight: .semibold), .foregroundColor: NSColor.white])
            let size = text.size()
            text.draw(at: NSPoint(x: badge.midX - size.width / 2, y: badge.midY - size.height / 2))
        }
    }
}

extension PDFView {
    /// Right after a jump `visiblePages` can still name the page before it, so go by where the page is.
    /// One page at a time, a hidden page converts to the same place as the one shown, so only the list can tell.
    func shows(_ page: PDFPage) -> Bool {
        let continuous = displayMode == .singlePageContinuous || displayMode == .twoUpContinuous
        guard continuous else { return visiblePages.contains(page) }
        return convert(page.bounds(for: displayBox), from: page).intersects(bounds)
    }
}

extension PDFContainerViewController {
    var helpHost: NSView { pdfView }

    func beginHelp(_ selection: SelectionContext, onMove: @escaping (HelpPlace?) -> Void) {
        var spans: [(page: PDFPage, range: NSRange)] = []
        if let current = pdfView.currentSelection, current.string?.trimmingCharacters(in: .whitespacesAndNewlines) == selection.text {
            for page in current.pages {
                for index in 0..<current.numberOfTextRanges(on: page) { spans.append((page, current.range(at: index, on: page))) }
            }
        } else if let page = selection.page.flatMap({ pdfView.document?.page(at: $0 - 1) }),
                  let range = LooseText.range(of: selection.text, in: page.string ?? "") {
            // Help can also open from a menu or a note, with nothing selected on the page.
            spans = [(page, range)]
        }
        let lines = spans.flatMap { span in
            let rects = Self.lineRects(span.range, on: span.page)
            let whole = rects.map { rect -> NSRect in
                let line = span.page.selectionForLine(at: NSPoint(x: rect.midX, y: rect.midY))?.bounds(for: span.page) ?? rect
                return line.height < rect.height * 1.6 ? line.union(rect) : rect
            }
            let column = whole.map(\.minX).min() ?? 0
            return zip(rects, whole).map { PDFHelp.Line(page: span.page, rect: $0, end: $1.maxX, column: column) }
        }
        help = PDFHelp(lines: lines, spans: spans, onMove: onMove)
        reportHelpPlace()
    }

    /// One rect per line of text. PDFKit cuts a line in two wherever the file spaces its letters oddly.
    private static func lineRects(_ range: NSRange, on page: PDFPage) -> [NSRect] {
        let pieces = (page.selection(for: range)?.selectionsByLine() ?? []).map { $0.bounds(for: page) }.filter { $0.width > 0.5 && $0.height > 0.5 }
        return pieces.reduce(into: []) { lines, piece in
            guard let last = lines.last, abs(last.midY - piece.midY) < min(last.height, piece.height) / 2,
                  piece.minX - last.maxX < piece.height * 3, piece.minX >= last.minX else { return lines.append(piece) }
            lines[lines.count - 1] = last.union(piece)
        }
    }

    func reportHelpPlace() {
        guard let help else { return }
        helpOverlay.needsDisplay = true
        help.onMove(helpPlace())
    }

    private func helpPlace() -> HelpPlace? {
        guard let help else { return nil }
        let shown = help.lines.filter { pdfView.shows($0.page) }
        guard let first = shown.first else { return nil }
        func rect(_ value: NSRect, _ page: PDFPage) -> NSRect { pdfView.convert(value, from: page) }
        let passage = shown.dropFirst().reduce(rect(first.rect, first.page)) { $0.union(rect($1.rect, $1.page)) }
        var line = first.rect
        line.size.width = max(line.width, first.end - line.minX)
        return HelpPlace(line: rect(line, first.page), passage: passage, edge: pageRowEdge(first.page))
    }

    /// The right edge of the page, or of the page beside it in a spread.
    private func pageRowEdge(_ page: PDFPage) -> CGFloat {
        let own = pdfView.convert(page.bounds(for: pdfView.displayBox), from: page)
        guard session.twoPages else { return own.maxX }
        return pdfView.visiblePages.map { pdfView.convert($0.bounds(for: pdfView.displayBox), from: $0) }
            .filter { $0.minY < own.maxY && $0.maxY > own.minY }.map(\.maxX).max() ?? own.maxX
    }

    func makeHelpRoom() {
        guard helpGutter == 0, let place = helpPlace(), let page = help?.lines.first?.page else { return }
        let lane = HelpCardController.lane
        overlay.marginTaken = true
        guard pdfView.frame.minX + place.edge + lane > view.bounds.width + 1 else { return }
        let gutter = view.bounds.width - pdfView.bounds.width
        let pageWidth = (pdfView.visiblePages + [page]).map { pdfView.convert($0.bounds(for: pdfView.displayBox), from: $0) }
            .reduce(NSRect.null) { $0.union($1) }.width
        let spare = pdfView.bounds.width + gutter - pageWidth
        let mode = publishesPosition ? session.fitMode : (lockedFit ?? session.fitMode)
        if spare >= lane + 24 {
            // The page stays centered in what is left, so taking this much puts a full lane beside it.
            setHelpGutter(min(2 * lane - spare, lane))
        } else if view.bounds.width >= 940, mode == .fitWidth || mode == .fitPage {
            setHelpGutter(lane)
        } else {
            overlay.marginTaken = false
        }
    }

    func releaseHelpRoom() {
        overlay.marginTaken = false
        guard helpGutter > 0 else { return }
        setHelpGutter(0)
    }

    private func setHelpGutter(_ gutter: CGFloat) {
        if gutter > 0 { helpSpot = help?.lines.first.map { ($0.page, NSPoint(x: $0.rect.minX, y: $0.rect.maxY)) } }
        // Hold the passage still, or the middle of the view once the reader has scrolled past it.
        let middle = NSPoint(x: pdfView.bounds.midX, y: pdfView.bounds.midY)
        let held = helpSpot.flatMap { pdfView.bounds.contains(pdfView.convert($0.point, from: $0.page)) ? $0 : nil }
        if gutter == 0 { helpSpot = nil }
        guard let page = held?.page ?? pdfView.page(for: middle, nearest: true) else { return }
        let spot = held?.point ?? pdfView.convert(middle, to: page)
        let before = pdfView.convert(spot, from: page)
        let scale = pdfView.scaleFactor
        helpGutter = gutter
        updateMarginGutter()
        view.layoutSubtreeIfNeeded()
        pdfView.layoutDocumentView()
        let moved = pdfView.convert(spot, from: page)
        if abs(moved.y - before.y) > 0.5, let clip = enclosingScrollClip(in: pdfView) {
            let from = clip.convert(NSPoint(x: 0, y: before.y), from: pdfView).y
            let to = clip.convert(NSPoint(x: 0, y: moved.y), from: pdfView).y
            clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: to - from)).origin)
            clip.enclosingScrollView?.reflectScrolledClipView(clip)
        }
        reportHelpPlace()
        guard abs(pdfView.scaleFactor - scale) < 0.001 else { return }
        slide(by: before.x - moved.x)
    }

    /// The page is already in its new place. This only shows it getting there.
    private func slide(by distance: CGFloat) {
        guard abs(distance) > 1, view.window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        for moving in [pdfView, ttsOverlay, helpOverlay, overlay] as [NSView] {
            let animation = CABasicAnimation(keyPath: "transform.translation.x")
            animation.fromValue = distance
            animation.toValue = 0
            animation.duration = 0.26
            animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            moving.layer?.add(animation, forKey: "help-room")
        }
    }

    func markHelp(_ quotes: [String], numbered: Bool) {
        guard let help else { return }
        var found: [(span: Int, range: NSRange)?] = []
        var at = (span: 0, location: 0)
        for quote in quotes {
            var hit: (span: Int, range: NSRange)?
            for index in help.spans.indices.dropFirst(at.span) where !quote.isEmpty {
                let span = help.spans[index]
                let from = max(span.range.location, index == at.span ? at.location : 0)
                guard let range = LooseText.range(ofQuote: quote, in: span.page.string ?? "", from: from), NSMaxRange(range) <= NSMaxRange(span.range) + 1 else { continue }
                // The first step starts where the passage does, even if its quote skips a few words.
                hit = (index, numbered && found.isEmpty && index == 0 ? NSUnionRange(range, NSRange(location: span.range.location, length: 0)) : range)
                at = (index, NSMaxRange(range))
                break
            }
            found.append(hit)
        }
        helpOverlay.marks = found.enumerated().map { index, hit in
            guard let hit else { return PDFHelpOverlay.Mark(rects: [], number: nil, column: 0) }
            var pieces = [(hit.span, hit.range)]
            if numbered {
                // A step runs until the next one starts.
                let next = found.dropFirst(index + 1).compactMap(\.self).first
                pieces = (hit.span...(next?.span ?? help.spans.count - 1)).map { at in
                    let start = at == hit.span ? hit.range.location : help.spans[at].range.location
                    let end = next.flatMap { $0.span == at ? $0.range.location : nil } ?? NSMaxRange(help.spans[at].range)
                    return (at, NSRange(location: start, length: max(0, end - start)))
                }
            }
            let rects = pieces.flatMap { at, range in
                Self.lineRects(range, on: help.spans[at].page).map { (page: help.spans[at].page, rect: $0) }
            }
            let column = rects.first.flatMap { first in help.lines.filter { $0.page === first.page }.map(\.column).min() } ?? 0
            return PDFHelpOverlay.Mark(rects: rects, number: numbered ? index + 1 : nil, column: column)
        }
    }

    func lightHelp(_ index: Int?) { helpOverlay.lit = index }

    func endHelp() {
        help = nil
        helpOverlay.lit = nil
        helpOverlay.marks = []
    }

    func selectParagraph() {
        guard let selection = pdfView.currentSelection, let page = selection.pages.first,
              let all = page.selection(for: page.bounds(for: pdfView.displayBox)) else { return }
        let top = page.bounds(for: pdfView.displayBox).maxY
        let lines = all.selectionsByLine().filter { $0.string?.contains { !$0.isWhitespace } == true && $0.numberOfTextRanges(on: page) > 0 }
        let boxes = lines.map { line -> PageParagraph.Line in
            let rect = line.bounds(for: page)
            return PageParagraph.Line(minX: rect.minX, maxX: rect.maxX, top: top - rect.maxY, bottom: top - rect.minY)
        }
        guard selection.numberOfTextRanges(on: page) > 0 else { return }
        let first = selection.range(at: 0, on: page)
        let last = selection.range(at: selection.numberOfTextRanges(on: page) - 1, on: page)
        let chosen = NSUnionRange(first, last)
        let touched = lines.indices.filter { NSIntersectionRange(lines[$0].range(at: 0, on: page), chosen).length > 0 }
        guard let low = touched.first, let high = touched.last, let span = PageParagraph.lines(boxes, around: low...high) else { return }
        let range = NSUnionRange(lines[span.lowerBound].range(at: 0, on: page), lines[span.upperBound].range(at: 0, on: page))
        guard let paragraph = page.selection(for: range) else { return }
        pdfView.setCurrentSelection(paragraph, animate: false)
        captureSelection()
    }

    func glowNote(_ id: String) {
        pdfView.clearSelection()
        guard let item = session.annotation(matching: id), let number = item.page, let page = pdfView.document?.page(at: number - 1) else { return }
        for rect in item.rects where rect.count >= 4 { flashRect(PDFStoredRects.pageRect(rect), on: page) }
    }
}
