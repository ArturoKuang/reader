import AppKit
import SwiftUI

final class ReviewWindowController: NSWindowController {
    let store = ReviewStore()

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 540),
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
        window.contentViewController = host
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
