import AppKit
import Combine
import ReaderCore
import SwiftUI

/// Keeps the help card next to the passage it is about: beside the page when there is room,
/// otherwise under the passage. Selecting text never moves the page. Asking for help may.
final class HelpCardController: NSObject {
    static let width: CGFloat = 300
    private static let writingGap: CGFloat = 26
    private static let outsideInset: CGFloat = 12
    /// From the page's edge: a gap for the line, the card, and the window's edge.
    static let lane: CGFloat = writingGap + width + outsideInset

    private(set) var model: PassageHelpModel?
    private weak var window: ReaderWindowController?
    private weak var pane: (any ReadingPaneContent)?
    private let stage = HelpStage()
    private var card: HelpCardSurface?
    private var hosting: NSHostingView<HelpCardView>?
    private var place: HelpPlace?
    private var beside = false
    private var naturalSize: CGSize = .zero
    private var watching = Set<AnyCancellable>()
    private var monitor: Any?
    private var roomRelease: DispatchWorkItem?

    var isShowing: Bool { model != nil }
    var isBeside: Bool { beside }
    var cardFrame: NSRect? { card.map { stage.convert($0.frame, to: nil) } }

    override init() {
        super.init()
        stage.onLayout = { [weak self] in self?.layoutCard(animated: false) }
    }

    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

    // MARK: - Opening and closing

    /// A finished selection. Words the reader is still writing are never thrown away for it.
    func offer(_ selection: SelectionContext, in pane: any ReadingPaneContent, window: ReaderWindowController) {
        guard model?.hasDraftNote != true else { return }
        open(PassageHelpModel(selection: selection, session: pane.session), in: pane, window: window)
    }

    func open(_ model: PassageHelpModel, in pane: any ReadingPaneContent, window: ReaderWindowController) {
        roomRelease?.cancel()
        self.model?.keepUnfinished()
        if self.pane !== pane { self.pane?.releaseHelpRoom() }
        takeDown(animated: false)
        self.model = model
        self.window = window
        self.pane = pane
        model.onClose = { [weak self] in self?.close(keepingRoom: false) }
        model.onKept = { [weak pane] id in pane?.glowNote(id) }

        let card = HelpCardSurface(frame: NSRect(x: 0, y: 0, width: Self.width, height: 60))
        let hosting = NSHostingView(rootView: view(for: model))
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        card.embed(hosting)
        card.alphaValue = 0
        self.card = card
        self.hosting = hosting
        let host = window.paneHost.view
        stage.frame = host.bounds
        stage.autoresizingMask = [.width, .height]
        host.addSubview(stage, positioned: .above, relativeTo: nil)
        stage.addSubview(card)

        model.$phase.removeDuplicates().sink { [weak self] phase in self?.phaseChanged(phase) }.store(in: &watching)
        model.$pieces.removeDuplicates().sink { [weak self] pieces in
            guard let self, let model = self.model, !pieces.isEmpty else { return }
            self.pane?.markHelp(pieces.map(\.quote), numbered: model.size == .argument)
        }.store(in: &watching)
        pane.beginHelp(model.selection) { [weak self] place in self?.moved(to: place) }
        installMonitor()
        layoutCard(animated: false)
        // A passage that cannot be found on the page still gets its card.
        DispatchQueue.main.async { [weak self] in self?.layoutCard(animated: false) }
    }

    /// For anything but the reader closing the card, so words they are in the middle of writing are kept.
    func close() {
        model?.keepUnfinished()
        close(keepingRoom: false)
    }

    private func close(keepingRoom: Bool) {
        guard model != nil else { return }
        takeDown(animated: true)
        if keepingRoom { return }
        pane?.releaseHelpRoom()
    }

    /// Closes at once, before the pane reloads or goes away.
    func tearDown(ifIn leaving: (any ReadingPaneContent)? = nil) {
        if let leaving, leaving !== pane { return }
        roomRelease?.cancel()
        model?.keepUnfinished()
        takeDown(animated: false)
        pane?.releaseHelpRoom()
        pane = nil
        stage.removeFromSuperview()
    }

    private func takeDown(animated: Bool) {
        guard let model else { return }
        model.onClose = nil
        model.stop()
        model.putAside()
        self.model = nil
        watching.removeAll()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        pane?.endHelp()
        returnFocus()
        stage.setWire(from: nil, to: .zero, color: .clear, within: .zero, draw: false)
        place = nil
        naturalSize = .zero
        beside = false
        hosting = nil
        guard let card else { return }
        self.card = nil
        card.leave(animated: animated)
    }

    private func returnFocus() {
        guard let card, let window = card.window else { return }
        // A text field's editor is the window's, so ask who it is editing for.
        let focused = window.firstResponder as? NSView
        let owner = (focused as? NSTextView)?.delegate as? NSView ?? focused
        if owner?.isDescendant(of: card) == true || focused?.isDescendant(of: card) == true {
            window.makeFirstResponder(pane?.helpHost)
        }
    }

    // MARK: - Keys and clicks

    /// Return asks for the help on offer.
    func handleReturn() -> Bool {
        guard let model, model.phase == .offer, card?.isHidden == false else { return false }
        model.start()
        return true
    }

    func handleEscape() -> Bool {
        guard let model else { return false }
        if !model.stepBack() { model.close() } else { returnFocus() }
        return true
    }

    private func installMonitor() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .leftMouseUp]) { [weak self] event in
            guard let self, let card = self.card, let window = card.window, event.window === window,
                  let pane = self.pane, event.type != .leftMouseUp else { return event }
            if card.bounds.contains(card.convert(event.locationInWindow, from: nil)) { return event }
            guard let host = self.stage.superview, let parent = host.superview,
                  let hit = host.hitTest(parent.convert(event.locationInWindow, from: nil)),
                  hit.isDescendant(of: pane.view), self.model?.hasDraftNote != true else { return event }
            // The text must not move under a drag that may be selecting the next passage.
            self.close(keepingRoom: true)
            self.releaseRoomAfterClick()
            return event
        }
    }

    /// Gives the page its place back once the click is over, unless it selected something new.
    private func releaseRoomAfterClick() {
        roomRelease?.cancel()
        let release = DispatchWorkItem { [weak self] in
            guard let self, self.model == nil else { return }
            if NSEvent.pressedMouseButtons != 0 {
                self.releaseRoomAfterClick()
            } else {
                self.pane?.releaseHelpRoom()
            }
        }
        roomRelease = release
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: release)
    }

    // MARK: - Placing the card

    private func view(for model: PassageHelpModel) -> HelpCardView {
        HelpCardView(model: model, actions: HelpCardActions(
            more: { [weak self] in self?.showMore() },
            light: { [weak self] in self?.pane?.lightHelp($0) },
            showSource: { [weak self] in self?.showSource($0) },
            openNote: { [weak self] in if let self, let pane = self.pane { self.window?.openNote($0, from: pane) } },
            resized: { [weak self, weak model] size in
                // SwiftUI is still laying the card out, and would undo a new size given to it now.
                DispatchQueue.main.async {
                    guard let self, self.model === model, self.naturalSize != size else { return }
                    let first = self.naturalSize.height == 0
                    self.naturalSize = size
                    self.layoutCard(animated: !first)
                }
            }
        ), beside: beside)
    }

    private func phaseChanged(_ phase: PassageHelpModel.Phase) {
        if phase != .offer {
            window?.notePopover.closeIfShown()
            pane?.makeHelpRoom()
        }
        layoutCard(animated: false, phase: phase)
    }

    /// The Read Aloud player took or gave back the bottom of the pane.
    func viewportChanged() { layoutCard(animated: false) }

    private func moved(to place: HelpPlace?) {
        self.place = place
        layoutCard(animated: false)
    }

    /// The part of the pane where text can be seen, in the stage's coordinates.
    private func viewport(of pane: any ReadingPaneContent, in window: NSWindow) -> NSRect {
        let host = pane.helpHost
        var area = stage.convert(pane.view.visibleRect, from: pane.view)
        let text = stage.convert(host.visibleRect, from: host)
        area.origin.y = text.minY
        area.size.height = max(0, text.height - pane.ttsBottomInset)
        return area.intersection(stage.convert(window.contentLayoutRect, from: nil))
    }

    private func layoutCard(animated: Bool, phase: PassageHelpModel.Phase? = nil) {
        guard let model, let pane, let card, let window = stage.window, naturalSize.height > 0 else { return }
        let phase = phase ?? model.phase
        let view = viewport(of: pane, in: window)
        guard view.width > 80, view.height > 80 else { return card.isHidden = true }
        let line = place.map { stage.convert($0.line, from: pane.helpHost) }
        let edge = place.map { stage.convert(NSPoint(x: $0.edge, y: 0), from: pane.helpHost).x }
        // A one-row offer often fits beside the column even before the
        // reader asks for the wider card. Selecting text never moves the page.
        let bare = phase == .offer && model.isBareOffer
        let width = bare ? ceil(naturalSize.width) : Self.width
        let offset: CGFloat = bare ? 14 : Self.writingGap
        let fits = edge.map { $0 + offset + width + Self.outsideInset <= view.maxX + 1 } ?? beside
        if fits != beside {
            beside = fits
            hosting?.rootView = self.view(for: model)
        }

        // The offer follows its passage offscreen in either position. An open
        // editor in the margin stays available while the reader checks a line.
        let passage = place.map { stage.convert($0.passage, from: pane.helpHost) }
        if (bare || !beside), let passage, !passage.intersects(view) {
            card.isHidden = true
            stage.setWire(from: nil, to: .zero, color: .clear, within: .zero, draw: false)
            return
        }
        let frame: NSRect
        if beside {
            let height = min(naturalSize.height, view.height - 28)
            let x = edge.map { $0 + offset } ?? card.frame.minX
            let wanted = line.map { $0.minY - 8 } ?? card.frame.minY
            let y = max(view.minY + 14, min(wanted, view.maxY - height - 14))
            frame = NSRect(x: x, y: y, width: width, height: height)
        } else {
            frame = Self.under(passage?.intersection(view), in: view, width: phase == .offer ? width : 380, height: naturalSize.height, small: phase == .offer)
        }
        let arriving = card.isHidden || card.alphaValue == 0
        card.isHidden = false
        card.move(to: frame.integral, animated: animated && !arriving)
        if arriving { card.arrive(fromSide: beside) }
        let own = phase == .writing
        let start = beside ? line.map { NSPoint(x: $0.maxX + 5, y: $0.midY) } : nil
        stage.setWire(from: start, to: NSPoint(x: frame.minX, y: frame.minY + 24), color: own ? HelpInk.ownLine : HelpInk.tutor, within: view, draw: arriving)
    }

    /// The offer sits just above the selection. An answer goes below it, where reading continues.
    static func under(_ passage: NSRect?, in view: NSRect, width: CGFloat, height: CGFloat, small: Bool) -> NSRect {
        let area = view.insetBy(dx: 8, dy: 8)
        let width = min(width, area.width)
        guard let passage else {
            let tall = min(height, area.height)
            return NSRect(x: area.midX - width / 2, y: area.midY - tall / 2, width: width, height: tall)
        }
        let above = passage.minY - 9 - area.minY
        let below = area.maxY - passage.maxY - 9
        let needed = min(height, 220)
        let goesBelow = small ? above < height && below >= above : below >= needed || below >= above
        let room = goesBelow ? below : above
        // A passage that fills the view leaves no space on either side, so the card covers its end.
        let tall = min(height, room >= min(needed, 90) ? room : area.height)
        let y = goesBelow ? passage.maxY + 9 : passage.minY - 9 - tall
        let x = min(max(passage.minX - 8, area.minX), area.maxX - width)
        return NSRect(x: x, y: min(max(y, area.minY), area.maxY - tall), width: width, height: tall)
    }

    // MARK: - Going somewhere from the card

    private func showSource(_ quote: String) {
        guard let session = pane?.session, let book = session.bookText, let window else { return }
        // The same words can appear twice, so the page nearest the passage wins.
        let start = model?.selection.page ?? session.page
        let nearest = book.pages.indices.sorted { abs((book.pages[$0].page ?? $0 + 1) - start) < abs((book.pages[$1].page ?? $1 + 1) - start) }
        for index in nearest {
            let page = book.pages[index]
            guard let range = LooseText.range(ofQuote: quote, in: page.text) else { continue }
            let target = ReadingPosition(page: page.page ?? (page.spineIndex ?? index) + 1, quote: (page.text as NSString).substring(with: range))
            session.recordJump(from: window.currentReadingPosition, to: target)
            pane?.reveal(target)
            return
        }
        session.showToast("That line could not be found in the book")
    }

    // MARK: - More

    private func showMore() {
        guard let card, let menu = moreMenu() else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: card.bounds.maxX - 40, y: card.bounds.maxY + 2), in: card)
    }

    func moreMenu() -> NSMenu? {
        guard let model, let session = pane?.session else { return nil }
        let menu = NSMenu()
        let colors = NSMenuItem()
        colors.view = HelpSwatchRow(current: session.existingHighlight(for: model.selection)?.color) { [weak self, weak menu] color in
            menu?.cancelTracking()
            self?.highlight(color)
        }
        menu.addItem(colors)
        menu.addItem(.separator())
        let listen = pane is PDFContainerViewController || session.isArticle || session.isEPUB
        let rows: [(String, Selector, Bool)] = [
            ("Select the Whole Paragraph", #selector(selectParagraph), true),
            ("Write a Note", #selector(writeNote), true),
            ("Listen from Here", #selector(listen(_:)), listen),
            ("Copy", #selector(copySelection), true),
        ]
        for (title, action, shown) in rows where shown {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let ask = NSMenuItem(title: "Ask in the Inspector…", action: #selector(askInInspector), keyEquivalent: "")
        ask.target = self
        menu.addItem(ask)
        return menu
    }

    private func highlight(_ color: Int) {
        guard let model, let session = pane?.session else { return }
        session.selection = model.selection
        let existing = session.existingHighlight(for: model.selection)
        if let existing, color == 0 || existing.color == color {
            session.deleteHighlight(id: existing.id)
        } else if let existing {
            session.recolorAnnotation(id: existing.id, color: color)
        } else if color > 0 {
            session.highlight(color: color)
        }
        close()
    }

    @objc private func selectParagraph() { pane?.selectParagraph() }

    /// Straight to the reader's own words, with no explanation first.
    @objc private func writeNote() { model?.write() }

    @objc private func listen(_ sender: Any?) {
        guard let session = pane?.session else { return }
        close()
        session.readFromSelection()
    }

    @objc private func copySelection() {
        guard let text = model?.selection.text else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        close()
    }

    @objc private func askInInspector() {
        guard let session = pane?.session else { return }
        close()
        session.openAskAI()
    }
}

/// Covers every pane so the card and its line can cross from the page into the margin.
/// Only the card takes clicks.
final class HelpStage: NSView {
    var onLayout: (() -> Void)?
    private let wire = HelpWire()

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        wire.autoresizingMask = [.width, .height]
        wire.frame = bounds
        addSubview(wire)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self || hit === wire ? nil : hit
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        onLayout?()
    }

    func setWire(from start: NSPoint?, to end: NSPoint, color: NSColor, within: NSRect, draw: Bool) {
        wire.show(start.map { wire.convert($0, from: self) }, wire.convert(end, from: self), color: color, within: wire.convert(within, from: self), draw: draw)
    }
}

/// The line from the passage to the card.
private final class HelpWire: NSView {
    private let shape = CAShapeLayer()
    private let visible = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        shape.fillColor = nil
        shape.lineWidth = 1.5
        shape.lineCap = .round
        visible.backgroundColor = NSColor.black.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(_ start: NSPoint?, _ end: NSPoint, color: NSColor, within: NSRect, draw: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let start, end.x > start.x else {
            shape.removeFromSuperlayer()
            return
        }
        if shape.superlayer == nil { layer?.addSublayer(shape) }
        layer?.mask = visible
        visible.frame = within
        let middle = (start.x + end.x) / 2
        let path = CGMutablePath()
        path.move(to: start)
        path.addCurve(to: end, control1: NSPoint(x: middle, y: start.y), control2: NSPoint(x: middle, y: end.y))
        shape.path = path
        effectiveAppearance.performAsCurrentDrawingAppearance { shape.strokeColor = color.cgColor }
        guard draw, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let grow = CABasicAnimation(keyPath: "strokeEnd")
        grow.fromValue = 0
        grow.duration = 0.26
        grow.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
        shape.add(grow, forKey: "grow")
    }
}

/// The white panel. Its shadow is drawn by the layer, so the content can still be clipped.
final class HelpCardSurface: NSView {
    private let clip = NSView()

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowOpacity = 0.16
        layer?.shadowRadius = 14
        layer?.shadowOffset = NSSize(width: 0, height: -5)
        clip.wantsLayer = true
        clip.layer?.cornerRadius = 12
        clip.layer?.cornerCurve = .continuous
        clip.layer?.masksToBounds = true
        clip.layer?.borderWidth = 0.5
        addSubview(clip)
        paint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func embed(_ content: NSView) {
        clip.addSubview(content)
        fit()
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        fit()
    }

    private func fit() {
        clip.frame = bounds
        clip.subviews.first?.frame = clip.bounds
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: 12, cornerHeight: 12, transform: nil)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    private func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            clip.layer?.backgroundColor = HelpInk.panel.cgColor
            clip.layer?.borderColor = HelpInk.line.cgColor
        }
    }

    // A click on the panel's own blank paper stays on the card.
    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}

    func move(to frame: NSRect, animated: Bool) {
        guard self.frame != frame else { return }
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            self.frame = frame
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.24
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            context.allowsImplicitAnimation = true
            animator().frame = frame
        }
    }

    func arrive(fromSide: Bool) {
        alphaValue = 1
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let slide = CABasicAnimation(keyPath: fromSide ? "transform.translation.x" : "transform.translation.y")
        slide.fromValue = fromSide ? 12 : 6
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        let group = CAAnimationGroup()
        group.animations = [slide, fade]
        group.duration = 0.24
        group.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
        layer?.add(group, forKey: "arrive")
    }

    func leave(animated: Bool) {
        guard animated, window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            removeFromSuperview()
            return
        }
        setAccessibilityHidden(true)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            animator().alphaValue = 0
        } completionHandler: { [weak self] in
            self?.removeFromSuperview()
        }
    }
}

/// Highlight colors as the first row of the card's menu.
private final class HelpSwatchRow: NSView {
    private let pick: (Int) -> Void

    init(current: Int?, pick: @escaping (Int) -> Void) {
        self.pick = pick
        super.init(frame: NSRect(x: 0, y: 0, width: 214, height: 32))
        for color in 1...6 {
            let swatch = SwatchControl(side: 26, dot: 16)
            swatch.checked = current == color
            if let rgb = HighlightPalette.rgb(color) { swatch.fill = NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1) }
            add(swatch, color, "Highlight \(HighlightCallout.name(for: color).capitalized)", AccessibilityID.highlightColor(color))
        }
        guard current != nil else { return }
        let remove = SwatchControl(side: 26, dot: 16)
        remove.removeStyle = true
        add(remove, 0, "Remove Highlight", DynamicAccessibilityID(rawValue: AccessibilityID.highlightRemove.rawValue))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func add(_ swatch: SwatchControl, _ color: Int, _ name: String, _ id: DynamicAccessibilityID) {
        swatch.tag = color
        swatch.toolTip = name
        swatch.setAccessibilityLabel(name)
        swatch.setAccessibilityIdentifier(id)
        swatch.target = self
        swatch.action = #selector(picked(_:))
        swatch.setFrameOrigin(NSPoint(x: 12 + CGFloat(subviews.count) * 28, y: 3))
        addSubview(swatch)
    }

    @objc private func picked(_ sender: NSControl) { pick(sender.tag) }
}
