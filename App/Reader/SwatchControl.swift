import AppKit

/// A round palette swatch. Shared by the help menu and the note popover so a color
/// always draws in its palette hue, with a checkmark and ring when it is the active one.
final class SwatchControl: NSControl {
    var fill: NSColor = .systemYellow { didSet { needsDisplay = true } }
    var checked = false { didSet { needsDisplay = true } }
    var removeStyle = false { didSet { needsDisplay = true } }
    private var hovered = false
    private let dot: CGFloat
    private let side: CGFloat

    init(side: CGFloat, dot: CGFloat) {
        self.dot = dot
        self.side = side
        super.init(frame: NSRect(x: 0, y: 0, width: side, height: side))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var fittingSize: NSSize { frame.size }
    override var intrinsicContentSize: NSSize { NSSize(width: side, height: side) }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { super.accessibilityLabel() ?? toolTip }
    override func accessibilityValue() -> Any? { checked ? 1 : 0 }
    override func accessibilityPerformPress() -> Bool { sendAction(action, to: target) }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(ovalIn: bounds.insetBy(dx: 4, dy: 4)).fill() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            sendAction(action, to: target)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let scale: CGFloat = hovered ? 1.15 : 1
        let side = dot * scale
        let rect = NSRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
        let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
        if removeStyle {
            NSColor.secondaryLabelColor.setStroke()
            circle.lineWidth = 1.25
            circle.stroke()
            let slash = NSBezierPath()
            slash.move(to: NSPoint(x: rect.minX + 3, y: rect.minY + 3))
            slash.line(to: NSPoint(x: rect.maxX - 3, y: rect.maxY - 3))
            slash.lineWidth = 1.25
            slash.lineCapStyle = .round
            slash.stroke()
        } else {
            fill.setFill()
            circle.fill()
            NSColor.black.withAlphaComponent(0.2).setStroke()
            circle.lineWidth = 0.5
            circle.stroke()
            if checked {
                let check = NSBezierPath()
                check.move(to: NSPoint(x: rect.midX - 3.2, y: rect.midY - 0.2))
                check.line(to: NSPoint(x: rect.midX - 0.8, y: rect.midY - 2.6))
                check.line(to: NSPoint(x: rect.midX + 3.6, y: rect.midY + 2.8))
                NSColor.black.withAlphaComponent(0.8).setStroke()
                check.lineWidth = 1.4
                check.lineCapStyle = .round
                check.lineJoinStyle = .round
                check.stroke()
            }
        }
        if hovered || checked {
            let ring = NSBezierPath(ovalIn: rect.insetBy(dx: -2.5, dy: -2.5))
            (hovered ? NSColor.controlAccentColor : NSColor.labelColor).setStroke()
            ring.lineWidth = hovered ? 1.5 : 1
            ring.stroke()
        }
    }
}
