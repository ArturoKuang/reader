import AppKit
import SwiftUI

/// Native AppKit `NSTextView` composer for Ask AI:
/// - Return / ⌘Return sends (guarded against IME composition via `hasMarkedText()`).
/// - ⇧Return / ⌥Return inserts a newline.
/// - ↑ on empty text recalls previous prompts.
/// - Esc stops in-flight AI or returns focus to the reading surface.
/// - Auto-grows cleanly between 1 and 5 lines (28–112pt).
struct AskComposerTextView: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var focusToken: Int
    var history: [String]
    var onSubmit: () -> Void
    var onEscape: () -> Void
    @Binding var measuredHeight: CGFloat

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let textView = ComposerNSTextView()
        textView.delegate = context.coordinator
        textView.coordinator = context.coordinator
        textView.isRichText = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.font = NSFont.systemFont(ofSize: 13)
        textView.textColor = ReaderCardPalette.primary
        textView.insertionPointColor = ReaderCardPalette.accent
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 2, height: 5)
        textView.minSize = NSSize(width: 0, height: 28)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 3
        textView.placeholder = placeholder
        textView.string = text
        textView.setAccessibilityIdentifier(AccessibilityID.askAIInput)
        textView.setAccessibilityLabel("Ask AI question")

        scroll.documentView = textView
        context.coordinator.textView = textView
        context.coordinator.lastFocusToken = focusToken
        DispatchQueue.main.async {
            context.coordinator.recomputeHeight()
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView else { return }
        if textView.placeholder != placeholder {
            textView.placeholder = placeholder
            textView.needsDisplay = true
        }
        if textView.string != text {
            context.coordinator.suppressTextChange = true
            textView.string = text
            let end = (text as NSString).length
            textView.setSelectedRange(NSRange(location: end, length: 0))
            context.coordinator.suppressTextChange = false
            textView.needsDisplay = true
            context.coordinator.recomputeHeight()
        }
        if focusToken != context.coordinator.lastFocusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async {
                guard let window = textView.window else { return }
                window.makeFirstResponder(textView)
                let end = (textView.string as NSString).length
                textView.setSelectedRange(NSRange(location: end, length: 0))
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: AskComposerTextView
        weak var textView: ComposerNSTextView?
        var lastFocusToken: Int = 0
        var suppressTextChange = false
        private var historyCursor: Int?

        init(parent: AskComposerTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard !suppressTextChange, let textView else { return }
            historyCursor = nil
            parent.text = textView.string
            textView.needsDisplay = true
            recomputeHeight()
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if textView.hasMarkedText() {
                return false
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                let flags = NSApp.currentEvent?.modifierFlags ?? []
                if flags.contains(.shift) || flags.contains(.option) {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                    return true
                }
                parent.onSubmit()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onEscape()
                return true
            }
            if commandSelector == #selector(NSResponder.moveUp(_:)) {
                let isEmpty = textView.string.isEmpty
                let atStart = textView.selectedRange().location == 0
                if (isEmpty || (historyCursor != nil && atStart)), !parent.history.isEmpty {
                    let nextIdx: Int
                    if let cursor = historyCursor {
                        nextIdx = max(0, cursor - 1)
                    } else {
                        nextIdx = parent.history.count - 1
                    }
                    historyCursor = nextIdx
                    let recalled = parent.history[nextIdx]
                    suppressTextChange = true
                    textView.string = recalled
                    textView.setSelectedRange(NSRange(location: (recalled as NSString).length, length: 0))
                    suppressTextChange = false
                    parent.text = recalled
                    textView.needsDisplay = true
                    recomputeHeight()
                    return true
                }
            }
            return false
        }

        func recomputeHeight() {
            guard let textView, let layoutManager = textView.layoutManager, let container = textView.textContainer else { return }
            layoutManager.ensureLayout(for: container)
            let used = layoutManager.usedRect(for: container).height
            let clamped = min(max(ceil(used + textView.textContainerInset.height * 2), 28), 112)
            if abs(parent.measuredHeight - clamped) > 0.5 {
                DispatchQueue.main.async {
                    self.parent.measuredHeight = clamped
                }
            }
        }
    }
}

final class ComposerNSTextView: NSTextView {
    var placeholder = ""
    weak var coordinator: AskComposerTextView.Coordinator?

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .foregroundColor: ReaderCardPalette.secondary,
            .font: font ?? NSFont.systemFont(ofSize: 13),
        ]
        let pad = textContainer?.lineFragmentPadding ?? 3
        placeholder.draw(
            at: NSPoint(x: textContainerOrigin.x + pad, y: textContainerOrigin.y),
            withAttributes: attributes
        )
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        coordinator?.recomputeHeight()
    }
}
