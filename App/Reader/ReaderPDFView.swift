import AppKit
import PDFKit
import ReaderCore

/// `PDFView` subclass that distinguishes highlight clicks from text-selection drags
/// and wires Reader's highlight and selection context menus.
final class ReaderPDFView: PDFView {
    weak var session: ReaderSession? {
        didSet { highlightMenu.session = session }
    }
    var onMouseUp: (() -> Void)?
    var highlightIDAt: ((NSPoint) -> String?)?
    private static let clickSlop: CGFloat = 4
    private var mouseDownPoint: NSPoint?
    private let highlightMenu = HighlightContextMenuBuilder()
    var onOpenHighlight: ((String, Bool) -> Void)?
    var onClickImageAt: ((NSPoint) -> Bool)?
    /// Opens the kept word at a point. False when there is none.
    var onClickWordAt: ((NSPoint) -> Bool)?
    var prepareSelection: (() -> Void)?
    /// "Read Aloud from Here", with the clicked point in view coordinates.
    var onReadAloud: ((NSPoint) -> Void)?
    var beginFind: (() -> Void)?
    var onPageDrawn: (() -> Void)?
    /// While Read Aloud is open on this pane, a plain click seeks instead of selecting.
    var isTTSActive: (() -> Bool)?
    var onTTSMouseDown: (() -> Void)?
    var onTTSClickSeek: ((NSPoint) -> Void)?
    var containsSelectionAt: ((NSPoint) -> Bool)?
    private static let ttsClickSlop: CGFloat = 6
    /// Recorded on mouse down, because following a link changes what is under the pointer.
    private var pressedOnLink = false
    /// Before and after PDFKit follows a link, so Back can return to where the reader was.
    var onLinkPressed: (() -> Void)?
    var onLinkFollowed: (() -> Void)?
    private var forwardingMagnify = false
    /// Recorded on mouse down so clicking to clear an existing selection does not enlarge an image.
    private var hadSelectionAtMouseDown = false

    override func goBack(_ sender: Any?) {
        if sender as AnyObject? === self {
            super.goBack(nil)
            return
        }
        if let wc = window?.windowController as? ReaderWindowController {
            wc.goBack(sender)
        } else {
            super.goBack(sender)
        }
    }

    override func goForward(_ sender: Any?) {
        if sender as AnyObject? === self {
            super.goForward(nil)
            return
        }
        if let wc = window?.windowController as? ReaderWindowController {
            wc.goForward(sender)
        } else {
            super.goForward(sender)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        mouseDownPoint = point
        pressedOnLink = areaOfInterest(for: point).contains(.linkArea)
        hadSelectionAtMouseDown = !(currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if isTTSActive?() == true {
            // First, so the page cannot scroll underneath the pointer.
            onTTSMouseDown?()
            // PDFKit would extend a retained selection anchor into a whole passage.
            let modifiers = event.modifierFlags.intersection([.shift, .command, .option, .control])
            if event.clickCount == 1, modifiers.isEmpty || modifiers == .shift { clearSelection() }
        }
        if pressedOnLink { onLinkPressed?() }
        super.mouseDown(with: event)
        // PDFKit on macOS 15+ tracks drags/clicks modally inside super.mouseDown and consumes
        // leftMouseUp without calling mouseUp(with:). Finish the gesture here when that happened.
        if mouseDownPoint != nil,
           let ending = window?.currentEvent ?? NSApp.currentEvent,
           ending.type == .leftMouseUp {
            finishPrimaryMouseRelease(with: ending)
        }
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        finishPrimaryMouseRelease(with: event)
    }

    private func finishPrimaryMouseRelease(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        mouseDownPoint = nil
        let point = convert(event.locationInWindow, from: nil)
        let listening = isTTSActive?() == true
        // A drag that selected text is a selection, even when it began or ended on a highlight.
        let slop = listening ? Self.ttsClickSlop : Self.clickSlop
        let dragged = hypot(point.x - start.x, point.y - start.y) > slop
        if listening, !dragged, !pressedOnLink, event.clickCount == 1 {
            clearSelection()
            session?.selection = nil
            onTTSClickSeek?(point)
            return
        }
        if !dragged, pressedOnLink { onLinkFollowed?() }
        let selecting = !(currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if !dragged, !selecting, onClickWordAt?(point) == true { return }
        if !dragged, !selecting, let id = highlightIDAt?(point) {
            onOpenHighlight?(id, event.modifierFlags.contains(.option))
            return
        }
        let plainClick = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        if !dragged, !selecting, !hadSelectionAtMouseDown, !pressedOnLink, plainClick, event.clickCount == 1,
           onClickImageAt?(point) == true {
            return
        }
        onMouseUp?()
    }

    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let id = highlightIDAt?(point) {
            NSMenu.popUpContextMenu(highlightMenu.menu(for: id), with: event, for: self)
            return
        }
        super.rightMouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let point = convert(event.locationInWindow, from: nil)
        if highlightIDAt?(point) != nil { return nil }
        // A selection somewhere else on screen does not belong to this click.
        let onSelection = containsSelectionAt?(point) == true
        if onSelection { prepareSelection?() }
        guard onSelection, let session, let text = session.selection?.text, !text.isEmpty else {
            // No selection here: read from the word under the pointer.
            let base = super.menu(for: event) ?? NSMenu()
            if !base.items.isEmpty { base.addItem(.separator()) }
            base.addItem(readAloudItem(at: point))
            return base
        }
        for title in ["Highlight", "Note", "Look Up", "Ask AI", "Read Aloud from Here", "Copy"] {
            let item = title == "Read Aloud from Here"
                ? readAloudItem(at: point)
                : NSMenuItem(title: title, action: #selector(selectionMenu(_:)), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        let word = text.split(separator: " ").first.map(String.init) ?? text
        let lookup = NSMenuItem(title: "Look Up “\(word)”", action: #selector(selectionMenu(_:)), keyEquivalent: "")
        lookup.target = self
        menu.addItem(lookup)
        let link = NSMenuItem(title: "Copy Link to Selection", action: #selector(selectionMenu(_:)), keyEquivalent: "")
        link.target = self
        menu.addItem(link)
        let search = NSMenuItem(title: "Search for “\(text.prefix(40))”", action: #selector(selectionMenu(_:)), keyEquivalent: "")
        search.target = self
        menu.addItem(search)
        return menu
    }

    private func readAloudItem(at point: NSPoint) -> NSMenuItem {
        let item = NSMenuItem(title: "Read Aloud from Here", action: #selector(readAloudFromPoint(_:)), keyEquivalent: "")
        AppShortcuts.apply(.readAloud, to: item)
        item.representedObject = NSValue(point: point)
        item.target = self
        return item
    }

    @objc private func readAloudFromPoint(_ sender: NSMenuItem) {
        guard let point = (sender.representedObject as? NSValue)?.pointValue else { return }
        onReadAloud?(point)
    }

    @objc private func selectionMenu(_ sender: NSMenuItem) {
        guard let session else { return }
        let title = sender.title
        if title == "Highlight" { session.highlight(color: session.package.state.lastHighlightColor) }
        else if title == "Note" { session.addNote() }
        else if title.hasPrefix("Look Up") { session.lookUp() }
        else if title == "Ask AI" { session.openAskAI() }
        else if title == "Copy" {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(session.selection?.text ?? "", forType: .string)
        } else if title == "Copy Link to Selection" {
            let link = CopyLink.make(path: session.bookURL.path, page: session.selection?.page, cfi: session.selection?.cfi, quote: session.selection?.text ?? "")
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(link.url, forType: .string)
        } else if title.hasPrefix("Search") {
            session.findQuery = session.selection?.text ?? ""
            beginFind?()
        }
    }

    override func draw(_ page: PDFPage, to context: CGContext) {
        super.draw(page, to: context)
        if onPageDrawn != nil {
            DispatchQueue.main.async { [weak self] in
                self?.onPageDrawn?()
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if document != nil, !visiblePages.isEmpty {
            onPageDrawn?()
        }
    }
    private var innerScrollView: NSScrollView? {
        subviews.first { $0 is NSScrollView } as? NSScrollView
    }

    override func magnify(with event: NSEvent) {
        guard !forwardingMagnify, let scroll = innerScrollView, scroll.allowsMagnification else {
            super.magnify(with: event)
            return
        }
        forwardingMagnify = true
        defer { forwardingMagnify = false }
        scroll.magnify(with: event)
    }

    override func smartMagnify(with event: NSEvent) {
        guard !forwardingMagnify, let scroll = innerScrollView, scroll.allowsMagnification else {
            super.smartMagnify(with: event)
            return
        }
        forwardingMagnify = true
        defer { forwardingMagnify = false }
        scroll.smartMagnify(with: event)
    }
}
