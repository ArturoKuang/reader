import AppKit

/// The card lives in the document pane, in the host's coordinates. A short
/// space below a passage can still fit a scrollable editor, otherwise the
/// card opens above the passage.
struct NoteCardPlacement {
    let frame: NSRect
    let below: Bool

    static func place(
        anchor: NSRect, viewport: NSRect, flipped: Bool, preferredHeight: CGFloat,
        fallback: NSRect? = nil, marginX: Double? = nil
    ) -> Self? {
        let passage = anchor.intersection(viewport)
        guard !passage.isEmpty else { return nil }
        // A compact saved note needs room for the header and at least one line.
        let minimum = max(84, preferredHeight - 34)
        // A user can drag a split pane down to 120 pt. Let the editor extend
        // across the divider in this case, while tracking only the source pane.
        var area = viewport.insetBy(dx: 8, dy: 8)
        if let fallback, area.width < 210 || area.height < minimum {
            area = fallback.insetBy(dx: 8, dy: 8)
        }
        if let marginX, marginX - area.minX - 8 >= 210 {
            area.size.width = min(area.width, marginX - area.minX - 8)
        }
        guard area.width >= 210, area.height >= 110 else { return nil }
        let width = min(364, area.width)
        let x = min(max(passage.minX, area.minX), area.maxX - width)
        let towardMin = passage.minY - area.minY - 8
        let towardMax = area.maxY - passage.maxY - 8
        let lower = flipped ? towardMax : towardMin
        let upper = flipped ? towardMin : towardMax
        let below = lower >= minimum || lower >= upper
        let room = below ? lower : upper
        // Full-page and standalone notes may not leave space on either side.
        let height = min(preferredHeight, room >= minimum ? room : area.height)
        let y = below == flipped ? passage.maxY + 8 : passage.minY - 8 - height
        let clamped = min(max(y, area.minY), area.maxY - height)
        return Self(frame: NSRect(x: x, y: clamped, width: width, height: height), below: below)
    }
}

/// Clip a full-sized card vertically so the editor never scales or rewraps during Unfold.
final class NoteCardSurface: NSView {
    var onAppearanceChange: (() -> Void)?
    private var transition = 0
    private var closing = false
    private let outline = CAShapeLayer()
    private(set) var pointerX: CGFloat?
    private var pointsUp = true

    func style(_ palette: ReaderCardPalette) {
        if outline.superlayer == nil { layer?.insertSublayer(outline, at: 0) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outline.fillColor = palette.surface.cgColor
        outline.strokeColor = palette.rule.cgColor
        outline.lineWidth = 0.75
        outline.lineJoin = .round
        CATransaction.commit()
    }

    /// Trace one continuous edge to avoid a seam across the base of the pointer.
    /// The 7 pt tip occupies the gap between the editor and the selected line.
    func point(to anchor: NSRect, below: Bool) {
        let x: CGFloat? = !bounds.intersects(anchor) && anchor.maxX >= 0 && anchor.minX <= bounds.width
            ? min(max(anchor.midX, 21), bounds.width - 21) : nil
        guard x != pointerX || pointsUp != below || outline.frame != bounds else { return }
        pointerX = x
        pointsUp = below
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outline.frame = bounds
        outline.path = Self.path(in: bounds, pointerX: x, pointsUp: below)
        CATransaction.commit()
    }

    /// Shared by the paper selection bar and note so the pointer joins the
    /// same continuous outline on both surfaces.
    static func path(in bounds: NSRect, pointerX x: CGFloat?, pointsUp: Bool) -> CGPath {
        let path = CGMutablePath()
        let box = bounds.insetBy(dx: 0.5, dy: 0.5)
        func edge(_ x: CGFloat, _ y: CGFloat) { path.addLine(to: CGPoint(x: x, y: y)) }
        func corner(_ x: CGFloat, _ y: CGFloat, _ endX: CGFloat, _ endY: CGFloat) {
            path.addArc(tangent1End: CGPoint(x: x, y: y), tangent2End: CGPoint(x: endX, y: endY), radius: 12)
        }
        let l = box.minX, r = box.maxX, t = box.maxY, b = box.minY
        path.move(to: CGPoint(x: l + 12, y: t))
        if let x, pointsUp { edge(x - 7, t); edge(x, t + 7); edge(x + 7, t) }
        corner(r, t, r, b)
        corner(r, b, l, b)
        if let x, !pointsUp { edge(x + 7, b); edge(x, b - 7); edge(x - 7, b) }
        corner(l, b, l, t)
        corner(l, t, r, t)
        path.closeSubpath()
        return path
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        closing ? nil : super.hitTest(point)
    }

    func cancelTransition() {
        transition += 1
        closing = false
        layer?.mask = nil
    }

    func unfold(opening: Bool, below: Bool) {
        let previous = layer?.mask?.presentation()
        cancelTransition()
        let duration = ReaderMotion.unfoldDuration(opening: opening)
        guard window?.isVisible == true, !isHidden, duration > 0, let layer else {
            if !opening { removeFromSuperview() }
            return
        }
        closing = !opening
        let current = transition
        let mask = CALayer()
        let fromTop = below != layer.isGeometryFlipped
        mask.anchorPoint = NSPoint(x: 0, y: fromTop ? 1 : 0)
        mask.position = NSPoint(x: 0, y: fromTop ? bounds.height + 8 : -8)
        let maskHeight = bounds.height + 8
        mask.bounds = NSRect(x: 0, y: 0, width: bounds.width, height: maskHeight)
        mask.backgroundColor = NSColor.black.cgColor
        let reveal = CABasicAnimation(keyPath: "bounds.size.height")
        reveal.duration = duration
        reveal.fromValue = previous?.bounds.height ?? (opening ? 0 : maskHeight)
        reveal.toValue = opening ? maskHeight : 0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.duration = duration
        fade.fromValue = previous?.opacity ?? (opening ? 0 : 1)
        fade.toValue = opening ? 1 : 0
        let group = CAAnimationGroup()
        group.duration = duration
        group.timingFunction = opening
            ? CAMediaTimingFunction(controlPoints: 0.22, 0.75, 0.2, 1)
            : CAMediaTimingFunction(controlPoints: 0.36, 0, 0.5, 1)
        group.animations = [reveal, fade]
        mask.opacity = opening ? 1 : 0
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, self.transition == current else { return }
            if !opening { self.removeFromSuperview() }
            self.cancelTransition()
        }
        layer.mask = mask
        mask.add(group, forKey: "unfold")
        CATransaction.commit()
    }
}
