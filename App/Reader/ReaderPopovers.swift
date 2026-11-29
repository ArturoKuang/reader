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
final class LookupPopoverController {
    private var popover: NSPopover?

    @discardableResult
    func dismissIfShown(session: ReaderSession) -> Bool {
        guard let popover, popover.isShown else { return false }
        popover.performClose(nil)
        self.popover = nil
        session.dismissLookup()
        return true
    }

    /// Closes the popover without dismissing the session's lookup, which other panes may show.
    func close() {
        popover?.close()
        popover = nil
    }

    func show(session: ReaderSession, relativeTo rect: NSRect?, of targetView: NSView, onDismiss: (() -> Void)? = nil) {
        guard session.lookup != nil, targetView.window != nil else { return }
        popover?.performClose(nil)
        popover = nil
        let host = NSHostingController(rootView: LookupCard(session: session) { [weak self, weak session] in
            self?.popover?.performClose(nil)
            self?.popover = nil
            session?.dismissLookup()
            onDismiss?()
        })
        host.sizingOptions = [.preferredContentSize]
        let pop = NSPopover()
        pop.contentViewController = host
        pop.behavior = .transient
        pop.animates = true
        let anchorRect: NSRect
        if let rect, rect.width > 0.5, rect.height > 0.5, targetView.bounds.intersects(rect) {
            anchorRect = rect
        } else {
            anchorRect = NSRect(x: targetView.bounds.midX - 1, y: targetView.bounds.midY - 1, width: 2, height: 2)
        }
        pop.show(relativeTo: anchorRect, of: targetView, preferredEdge: .maxY)
        popover = pop
    }
}

/// Shared alert presenter for vault concept markers across PDF and WebKit panes.
enum ConceptAlertPresenter {
    static func present(_ concept: Concept, session: ReaderSession) {
        let alert = NSAlert()
        alert.messageText = "\(concept.id) \(concept.title)"
        var detail: [String] = []
        if let claim = concept.claim { detail.append("Claim: \(claim)") }
        if let trap = concept.trap { detail.append("Trap: \(trap)") }
        alert.informativeText = detail.joined(separator: "\n")
        alert.addButton(withTitle: "Ask tutor about this")
        alert.addButton(withTitle: "Close")
        if alert.runModal() == .alertFirstButtonReturn {
            session.askAboutConcept(concept)
        }
    }
}
