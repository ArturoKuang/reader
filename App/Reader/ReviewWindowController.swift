import AppKit
import SwiftUI

final class ReviewWindowController: NSWindowController {
    let store = ReviewStore()

    init() {
        let size = NSSize(width: 760, height: 540)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Daily Review"
        window.minSize = NSSize(width: 600, height: 420)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        let host = NSHostingController(rootView: ReviewView(store: store, onClose: { [weak self] in
            self?.window?.close()
        }))
        // Keep the reader's window size as the contents change between questions and answers.
        host.sizingOptions = []
        window.contentViewController = host
        window.setContentSize(size)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func present() {
        store.reload()
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
