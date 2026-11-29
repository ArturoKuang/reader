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
    var prepareSelection: (() -> Void)?
    /// "Read Aloud from Here", with the clicked point in view coordinates.
    var onReadAloud: ((NSPoint) -> Void)?
    var beginFind: (() -> Void)?
    var onPageDrawn: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        let point = convert(event.locationInWindow, from: nil)
        defer { mouseDownPoint = nil }
        // A drag that selected text is a selection, even when it began or ended on a highlight.
        let dragged = mouseDownPoint.map { hypot(point.x - $0.x, point.y - $0.y) > Self.clickSlop } ?? false
        let selecting = !(currentSelection?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if !dragged, !selecting, let id = highlightIDAt?(point) {
            onOpenHighlight?(id, event.modifierFlags.contains(.option))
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
        prepareSelection?()
        guard let session, let text = session.selection?.text, !text.isEmpty else {
            // No selection: read from the word under the pointer.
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
        let item = NSMenuItem(title: "Read Aloud from Here", action: #selector(readAloudFromPoint(_:)), keyEquivalent: "r")
        item.keyEquivalentModifierMask = [.command, .option]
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
        else if title == "Ask AI" { session.show(tab: .askAI) }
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
}
