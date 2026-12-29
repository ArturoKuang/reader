import AppKit

/// SwiftUI may build the editor several turns of the run loop before it
/// joins its window. Apply a focus request once, after it is attached.
class ReaderInputTextView: NSTextView {
    enum FocusPosition { case selection, end }
    private var pendingFocus: FocusPosition?

    func requestFocus(at position: FocusPosition = .selection) {
        pendingFocus = position
        focusIfAttached()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusIfAttached()
    }

    private func focusIfAttached() {
        guard pendingFocus != nil, let window else { return }
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.window === window, let position = self.pendingFocus else { return }
            self.pendingFocus = nil
            if window.makeFirstResponder(self), position == .end {
                self.setSelectedRange(NSRange(location: self.string.utf16.count, length: 0))
            }
        }
    }
}
