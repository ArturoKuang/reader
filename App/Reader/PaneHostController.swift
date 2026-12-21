import AppKit

/// Side-by-side or horizontally stacked document panes inside the center split item.
/// A narrow window temporarily stacks side-by-side panes vertically while remembering
/// the user's preferred orientation. Nothing here is saved.
///
/// `view` is a plain container that holds `split` edge to edge. Views that float
/// over every pane (the Read Aloud pill) belong in `view`, never in `split`:
/// `NSSplitView` makes each subview an arranged pane and pins it to its edges,
/// so a fixed-height subview there drags the whole window down to that height.
final class PaneHostController: NSViewController, NSSplitViewDelegate {
    static let sideBySideMinWidth: CGFloat = 900
    static let minPaneThickness: CGFloat = 120

    let split = NSSplitView()
    private var lowerEdge: NSLayoutConstraint?
    private weak var folio: NSView?

    func installFolio(_ strip: NSView) {
        strip.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(strip)
        folio = strip
        NSLayoutConstraint.activate([
            strip.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            strip.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            strip.heightAnchor.constraint(equalToConstant: 38),
        ])
        showFolio(true)
    }

    func showFolio(_ visible: Bool) {
        folio?.isHidden = !visible
        lowerEdge?.constant = visible ? -38 : 0
    }
    private(set) var panes: [NSViewController] = []
    private(set) var activeIndex = 0
    /// User-chosen split orientation: `true` for side by side, `false` for horizontal (top/bottom) stack.
    private(set) var preferredSideBySide = true
    private var needsEqualShare = false
    private var equalizationGeneration: UInt64 = 0
    private var isEqualizing = false

    override func loadView() {
        split.isVertical = true
        split.dividerStyle = .thin
        split.delegate = self
        split.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        container.addSubview(split)
        let lower = split.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        lowerEdge = lower
        NSLayoutConstraint.activate([
            split.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            split.topAnchor.constraint(equalTo: container.topAnchor),
            lower,
        ])
        view = container
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if needsEqualShare {
            equalizePanes()
        }
    }

    func adopt(_ controller: NSViewController) {
        add(controller)
        showBorder()
    }

    func replace(at index: Int, with controller: NSViewController) {
        guard panes.indices.contains(index) else { return }
        let old = panes[index]
        split.removeArrangedSubview(old.view)
        old.view.removeFromSuperview()
        old.removeFromParent()
        addChild(controller)
        controller.view.wantsLayer = true
        split.insertArrangedSubview(controller.view, at: index)
        panes[index] = controller
        showBorder()
    }

    func addPane(_ controller: NSViewController, sideBySide: Bool, windowWidth: CGFloat? = nil) {
        preferredSideBySide = sideBySide
        let width = windowWidth ?? view.window?.frame.width ?? Self.sideBySideMinWidth
        let effectiveVertical = sideBySide && width >= Self.sideBySideMinWidth
        let orientationChanged = split.isVertical != effectiveVertical
        if orientationChanged {
            split.isVertical = effectiveVertical
        }
        add(controller)
        split.adjustSubviews()
        scheduleEqualization()
        showBorder()
    }

    /// Closes the active pane when another one remains.
    func closeActive() -> Bool {
        guard panes.count > 1 else { return false }
        let pane = panes.remove(at: activeIndex)
        split.removeArrangedSubview(pane.view)
        pane.view.removeFromSuperview()
        pane.removeFromParent()
        activeIndex = min(activeIndex, panes.count - 1)
        equalizationGeneration &+= 1
        needsEqualShare = false
        if panes.count == 1 {
            preferredSideBySide = true
            split.isVertical = true
        }
        split.adjustSubviews()
        if panes.count > 1 {
            scheduleEqualization()
        }
        showBorder()
        return true
    }

    func focus(at index: Int) {
        guard panes.indices.contains(index) else { return }
        activeIndex = index
        showBorder()
    }

    func focusNext(backward: Bool) {
        guard panes.count > 1 else { return }
        let delta = backward ? -1 : 1
        activeIndex = (activeIndex + delta + panes.count) % panes.count
        showBorder()
    }

    func stackForWindowWidth(_ width: CGFloat) {
        guard panes.count > 1 else { return }
        let desired = preferredSideBySide && width >= Self.sideBySideMinWidth
        guard split.isVertical != desired else { return }
        split.isVertical = desired
        split.adjustSubviews()
        scheduleEqualization()
    }

    func index(at windowPoint: NSPoint) -> Int? {
        for (index, pane) in panes.enumerated() {
            let local = pane.view.convert(windowPoint, from: nil)
            if pane.view.bounds.contains(local) { return index }
        }
        return nil
    }

    /// Portion of the top of `split` covered by the window's unified toolbar when full-height layout is on.
    private var topToolbarInset: CGFloat {
        guard let window = view.window else { return 0 }
        let topInWindow = split.convert(split.bounds, to: nil).maxY
        return max(0, topInWindow - window.contentLayoutRect.maxY)
    }

    private func add(_ controller: NSViewController) {
        addChild(controller)
        controller.view.wantsLayer = true
        for index in split.subviews.indices {
            split.setHoldingPriority(.defaultLow, forSubviewAt: index)
        }
        split.addArrangedSubview(controller.view)
        if let index = split.subviews.firstIndex(where: { $0 === controller.view }) {
            split.setHoldingPriority(.defaultLow, forSubviewAt: index)
        }
        panes.append(controller)
    }

    private func scheduleEqualization() {
        guard panes.count > 1 else { return }
        needsEqualShare = true
        equalizationGeneration &+= 1
        let generation = equalizationGeneration
        view.layoutSubtreeIfNeeded()
        equalizePanes()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.equalizationGeneration == generation else { return }
            self.view.layoutSubtreeIfNeeded()
            self.equalizePanes()
            self.needsEqualShare = false
        }
    }

    private func equalizePanes() {
        guard panes.count > 1, !isEqualizing else { return }
        let vertical = split.isVertical
        let total = vertical ? split.bounds.width : split.bounds.height
        let inset = vertical ? 0 : topToolbarInset
        let divider = split.dividerThickness
        let available = total - inset - divider * CGFloat(panes.count - 1)
        guard available > 40 else { return }

        isEqualizing = true
        defer { isEqualizing = false }

        let share = floor(available / CGFloat(panes.count))
        var position = inset + share
        for index in 0..<(panes.count - 1) {
            split.setPosition(position, ofDividerAt: index)
            position += share + divider
        }
    }

    private func showBorder() {
        let accent = panes.count > 1
        for (index, pane) in panes.enumerated() {
            pane.view.layer?.borderWidth = 0
            let ring = pane.view.subviews.first { $0.identifier == PaneFocusRing.identifier }
            ring?.layer?.borderWidth = accent && index == activeIndex ? 2 : 0
            ring?.layer?.borderColor = NSColor.controlAccentColor.cgColor
        }
    }

    // MARK: - NSSplitViewDelegate

    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool {
        false
    }

    func splitView(_ splitView: NSSplitView, shouldAdjustSizeOfSubview view: NSView) -> Bool {
        true
    }

    func splitView(
        _ splitView: NSSplitView,
        constrainMinCoordinate proposedMinimumPosition: CGFloat,
        ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
        let total = splitView.isVertical ? splitView.bounds.width : splitView.bounds.height
        guard total > 200 else { return proposedMinimumPosition }
        let inset = (!splitView.isVertical && dividerIndex == 0) ? topToolbarInset : 0
        let remaining = max(0, total - proposedMinimumPosition - inset)
        let minThickness = min(Self.minPaneThickness, remaining * 0.3)
        return proposedMinimumPosition + inset + minThickness
    }

    func splitView(
        _ splitView: NSSplitView,
        constrainMaxCoordinate proposedMaximumPosition: CGFloat,
        ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
        let total = splitView.isVertical ? splitView.bounds.width : splitView.bounds.height
        guard total > 200 else { return proposedMaximumPosition }
        let minThickness = min(Self.minPaneThickness, proposedMaximumPosition * 0.3)
        return max(0, proposedMaximumPosition - minThickness)
    }
}
