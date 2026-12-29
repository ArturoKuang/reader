import AppKit
import SwiftUI

/// Native AppKit `NSTextView` wrapper for Study and Review editors so focus, placeholders,
/// and `NSAccessibility` identification work reliably on macOS.
struct LearningTextView: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var accessibilityID: AccessibilityID
    var accessibilityLabel: String
    var useSerif: Bool = true
    var isEditable: Bool = true
    var focusToken: Int = 0

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = WrappingScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor
        scroll.borderType = .noBorder

        let textView = PlaceholderLearningNSTextView(frame: NSRect(x: 0, y: 0, width: 240, height: 96))
        textView.delegate = context.coordinator
        textView.isEditable = isEditable
        textView.isSelectable = true
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.font = resolvedFont()
        textView.textColor = .labelColor
        textView.insertionPointColor = .controlAccentColor
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.minSize = NSSize(width: 0, height: 80)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 220, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.lineFragmentPadding = 3
        textView.placeholder = placeholder
        textView.string = text
        textView.setAccessibilityIdentifier(accessibilityID.rawValue)
        textView.setAccessibilityLabel(accessibilityLabel)

        scroll.documentView = textView
        scroll.onLayout = { [weak scroll, weak textView] in
            guard let scroll, let textView else { return }
            let width = max(40, scroll.contentSize.width)
            if abs(textView.frame.width - width) > 0.5 {
                textView.setFrameSize(NSSize(width: width, height: max(textView.frame.height, scroll.contentSize.height)))
                if let container = textView.textContainer {
                    container.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
                    textView.layoutManager?.ensureLayout(for: container)
                }
            }
        }
        context.coordinator.textView = textView
        if focusToken > 0 {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async {
                textView.window?.makeFirstResponder(textView)
            }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView else { return }
        if textView.isEditable != isEditable {
            textView.isEditable = isEditable
        }
        if textView.placeholder != placeholder {
            textView.placeholder = placeholder
            textView.needsDisplay = true
        }
        if textView.string != text {
            context.coordinator.suppressChange = true
            let selected = textView.selectedRange()
            textView.string = text
            let length = (text as NSString).length
            textView.setSelectedRange(NSRange(location: min(selected.location, length), length: 0))
            context.coordinator.suppressChange = false
            textView.needsDisplay = true
        }
        if focusToken > 0 && focusToken != context.coordinator.lastFocusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async {
                textView.window?.makeFirstResponder(textView)
            }
        }
    }

    private func resolvedFont() -> NSFont {
        if useSerif, let descriptor = NSFont.systemFont(ofSize: 13.5).fontDescriptor.withDesign(.serif),
           let serif = NSFont(descriptor: descriptor, size: 13.5) {
            return serif
        }
        return NSFont.systemFont(ofSize: 12.5)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: LearningTextView
        weak var textView: PlaceholderLearningNSTextView?
        var lastFocusToken: Int = 0
        var suppressChange = false

        init(parent: LearningTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard !suppressChange, let textView else { return }
            parent.text = textView.string
            textView.needsDisplay = true
        }
    }
}

final class WrappingScrollView: NSScrollView {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }
}

final class PlaceholderLearningNSTextView: NSTextView {
    var placeholder = ""

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: HelpInk.muted,
            .font: font ?? NSFont.systemFont(ofSize: 13),
        ]
        let pad = textContainer?.lineFragmentPadding ?? 3
        let inset = textContainerOrigin.x + pad
        let area = bounds.insetBy(dx: inset, dy: textContainerOrigin.y)
        placeholder.draw(in: area, withAttributes: attrs)
    }
}
