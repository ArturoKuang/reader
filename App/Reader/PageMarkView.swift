import AppKit
import PDFKit
import ReaderCore

/// A small yellow square in the page's margin. Filled, it is a note on a whole passage.
/// Hollow, the line beside it touches a note the reader wrote somewhere else.
final class PageMarkView: NSView {
    static let side: CGFloat = 22
    private let square = CALayer()
    private let hollow: Bool
    var onOpen: ((PageMarkView, Bool) -> Void)?
    var onHover: ((Bool) -> Void)?
    /// The line under the words already shows this note, so the square is only there for VoiceOver.
    var quiet = false { didSet { square.isHidden = quiet } }

    init(id: String, hollow: Bool, label: String) {
        self.hollow = hollow
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        identifier = NSUserInterfaceItemIdentifier(id)
        wantsLayer = true
        let size: CGFloat = hollow ? 9 : 7
        square.frame = NSRect(x: (Self.side - size) / 2, y: (Self.side - size) / 2, width: size, height: size)
        square.cornerRadius = hollow ? 3 : 2
        square.borderWidth = hollow ? 2 : 0
        layer?.addSublayer(square)
        toolTip = label
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        paint(inside: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // Pages stay white in dark mode, so the mark keeps its light color.
    private static let line = NSColor(srgbRed: 0xef / 255, green: 0xc4 / 255, blue: 0x41 / 255, alpha: 1).cgColor

    private func paint(inside: Bool) {
        square.borderColor = Self.line
        square.backgroundColor = hollow && !inside ? nil : Self.line
        square.transform = inside ? CATransform3DMakeScale(1.2, 1.2, 1) : CATransform3DIdentity
    }

    override func hitTest(_ point: NSPoint) -> NSView? { quiet ? nil : super.hitTest(point) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .cursorUpdate], owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        paint(inside: true)
        onHover?(true)
    }

    override func mouseExited(with event: NSEvent) {
        paint(inside: false)
        onHover?(false)
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.pointingHand.set() }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onOpen?(self, event.modifierFlags.contains(.option)) }
    }

    override func accessibilityPerformPress() -> Bool {
        onOpen?(self, false)
        return true
    }
}

/// The yellow line under words the reader wrote about or kept. It is drawn with the page and
/// never saved into the file.
final class NoteLineAnnotation: PDFAnnotation {
    init(under rect: NSRect) {
        super.init(bounds: rect.insetBy(dx: 0, dy: -2.5), forType: .underline, withProperties: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        context.saveGState()
        context.setFillColor(CGColor(srgbRed: 0xef / 255, green: 0xc4 / 255, blue: 0x41 / 255, alpha: 1))
        context.fill(CGRect(x: bounds.minX, y: bounds.minY + 0.6, width: bounds.width, height: 1.7))
        context.restoreGState()
    }
}
