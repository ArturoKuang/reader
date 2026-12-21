import AppKit
import ReaderCore
import SwiftUI
import WebKit

/// `WKUserContentController` retains its handlers, and the web view the controller owns
/// retains that. This weak proxy breaks the cycle back to the view controller.
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: WKScriptMessageHandler?

    init(_ target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

/// Shared Preview-style lookup popover presenter used by PDF and WebKit panes.
/// Implements `NSPopoverDelegate` so transient dismissal cleanly cancels in-flight AI lookups
/// and syncs appearance with the host window.
final class LookupPopoverController: NSObject, NSPopoverDelegate {
    private var popover: NSPopover?
    private weak var activeSession: ReaderSession?
    private var onDismissCallback: (() -> Void)?

    @discardableResult
    func dismissIfShown(session: ReaderSession) -> Bool {
        guard let popover, popover.isShown else { return false }
        self.popover = nil
        self.activeSession = nil
        let cb = onDismissCallback
        onDismissCallback = nil
        popover.performClose(nil)
        session.dismissLookup()
        cb?()
        return true
    }

    /// Closes the popover without dismissing the session's lookup, which other panes may show.
    func close() {
        let current = popover
        popover = nil
        activeSession = nil
        onDismissCallback = nil
        current?.delegate = nil
        current?.close()
    }

    func show(session: ReaderSession, relativeTo rect: NSRect?, of targetView: NSView, onDismiss: (() -> Void)? = nil) {
        guard session.lookup != nil, targetView.window != nil else { return }
        close()
        activeSession = session
        onDismissCallback = onDismiss
        let pop = NSPopover()
        let host = NSHostingController(rootView: LookupCard(session: session) { [weak self, weak session, weak pop] in
            guard let self, let pop, self.popover === pop else { return }
            let current = self.popover
            self.popover = nil
            self.activeSession = nil
            let cb = self.onDismissCallback
            self.onDismissCallback = nil
            current?.delegate = nil
            current?.performClose(nil)
            session?.dismissLookup()
            cb?()
        })
        host.sizingOptions = [.preferredContentSize]
        pop.contentViewController = host
        pop.behavior = .transient
        pop.animates = false
        pop.appearance = targetView.window?.effectiveAppearance
        pop.delegate = self
        let anchorRect: NSRect
        if let rect, rect.width > 0.5, rect.height > 0.5, targetView.bounds.intersects(rect) {
            anchorRect = rect
        } else {
            anchorRect = NSRect(x: targetView.bounds.midX - 1, y: targetView.bounds.midY - 1, width: 2, height: 2)
        }
        popover = pop
        pop.show(relativeTo: anchorRect, of: targetView, preferredEdge: targetView.isFlipped ? .maxY : .minY)
    }

    func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover, closed === popover else { return }
        popover = nil
        let session = activeSession
        activeSession = nil
        let cb = onDismissCallback
        onDismissCallback = nil
        session?.dismissLookup()
        cb?()
    }
}
