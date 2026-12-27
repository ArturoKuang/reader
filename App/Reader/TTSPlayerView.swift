import AppKit
import QuartzCore
import ReaderCore

/// The pill's surface, chosen from the document theme rather than the system alone.
enum TTSPlayerTheme: Equatable {
    case light, dark, paper

    fileprivate var palette: TTSPlayerPalette {
        func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
            NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
        }
        switch self {
        case .dark:
            return TTSPlayerPalette(
                tint: rgb(38, 38, 37, 0.98), border: rgb(255, 255, 255, 0.14), primary: rgb(236, 236, 234),
                secondary: rgb(168, 167, 163), track: rgb(255, 255, 255, 0.20), hover: rgb(255, 255, 255, 0.11),
                shadow: 0.38
            )
        case .light:
            return TTSPlayerPalette(
                tint: rgb(255, 255, 255, 0.98), border: rgb(0, 0, 0, 0.12), primary: rgb(34, 33, 31),
                secondary: rgb(110, 108, 103), track: rgb(0, 0, 0, 0.16), hover: rgb(0, 0, 0, 0.07),
                shadow: 0.18
            )
        case .paper:
            return TTSPlayerPalette(
                tint: rgb(249, 243, 230, 0.98), border: rgb(43, 33, 24, 0.18), primary: rgb(43, 33, 24),
                secondary: rgb(96, 78, 64), track: rgb(43, 33, 24, 0.16), hover: rgb(43, 33, 24, 0.07),
                shadow: 0.18
            )
        }
    }
}

private struct TTSPlayerPalette {
    var tint: NSColor
    var border: NSColor
    var primary: NSColor
    var secondary: NSColor
    var track: NSColor
    var hover: NSColor
    var shadow: Float
}

/// The floating Read Aloud pill. It renders `TTSEngineState` and reports intents.
final class TTSPlayerView: NSView {
    static let height: CGFloat = 78
    static let cornerRadius: CGFloat = 16

    static func width(forPane paneWidth: CGFloat) -> CGFloat {
        min(460, max(288, paneWidth - 32))
    }

    var onClose: (() -> Void)?
    var onPlayPause: (() -> Void)?
    var onSkip: ((TimeInterval) -> Void)?
    var onStepSentence: ((Int) -> Void)?
    /// A scrubber commit: the position `0...1` and the chapter it is a position in.
    var onSeek: ((Double, Int) -> Void)?
    /// Stop listening and get help with the sentence being read.
    var onExplain: (() -> Void)?
    var onSelectMode: ((TTSReadingMode) -> Void)?
    var onSelectSpeed: ((Double) -> Void)?
    var onSelectPacerWPM: ((Int) -> Void)?
    var onSelectVoice: ((String?) -> Void)?
    var onSetFollow: ((Bool) -> Void)?
    var onSetSpotlight: ((Bool) -> Void)?
    var onSetRampEnabled: ((Bool) -> Void)?
    var onSelectRampTargetRate: ((Double) -> Void)?
    var onSelectRampTargetWPM: ((Int) -> Void)?
    /// Shown when a chapter has no title.
    var fallbackTitle = ""

    private(set) var theme = TTSPlayerTheme.light
    private var state = TTSEngineState()

    private let effect = NSVisualEffectView()
    private let content = TTSPillContentView()
    /// What the voice is doing while there is nothing to hear yet. It stands in for the track.
    private let statusLabel = NSTextField(labelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "0:00")
    private let scrubber = TTSScrubberControl()
    private let closeButton = TTSPillButton(symbol: "xmark", pointSize: 12.5, weight: .semibold, radius: 14)
    private let backButton = TTSPillButton(symbol: "backward.end.fill", pointSize: 13, weight: .medium, radius: 7)
    private let playButton = TTSPillButton(symbol: "play.fill", pointSize: 17, weight: .semibold, radius: 16)
    private let forwardButton = TTSPillButton(symbol: "forward.end.fill", pointSize: 13, weight: .medium, radius: 7)
    private let explainButton = TTSPillButton(symbol: nil, pointSize: 13, weight: .medium, radius: 8)
    private let speedButton = TTSPillButton(symbol: nil, pointSize: 13, weight: .semibold, radius: 6)
    private let spotlightButton = TTSPillButton(symbol: "viewfinder", pointSize: 13, weight: .medium, radius: 7)
    private let followButton = TTSPillButton(symbol: "text.line.first.and.arrowtriangle.forward", pointSize: 13, weight: .medium, radius: 7)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowRadius = 12
        layer?.shadowOffset = NSSize(width: 0, height: -4)

        // Blend with the document underneath, not with whatever is behind the window.
        effect.blendingMode = .withinWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = Self.cornerRadius
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        addSubview(effect)

        content.wantsLayer = true
        content.layer?.cornerRadius = Self.cornerRadius
        content.layer?.cornerCurve = .continuous
        content.layer?.borderWidth = 0.5
        effect.addSubview(content)

        statusLabel.font = .systemFont(ofSize: 11.5)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.maximumNumberOfLines = 1
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        timeLabel.alignment = .right

        let controls: [NSView] = [statusLabel, timeLabel, scrubber, closeButton, backButton, playButton, forwardButton, explainButton, speedButton, spotlightButton, followButton]
        controls.forEach(content.addSubview)

        closeButton.describe("Close Read Aloud (Esc)")
        closeButton.setAccessibilityIdentifier(AccessibilityID.ttsCloseButton)
        backButton.setAccessibilityIdentifier(AccessibilityID.ttsBackButton)
        playButton.setAccessibilityIdentifier(AccessibilityID.ttsPlayPauseButton)
        forwardButton.setAccessibilityIdentifier(AccessibilityID.ttsForwardButton)
        explainButton.describe("Stop listening and explain this sentence")
        explainButton.setAccessibilityIdentifier(AccessibilityID.ttsExplainButton)
        speedButton.describe("Playback mode, speed & voice")
        speedButton.setAccessibilityIdentifier(AccessibilityID.ttsSpeedVoiceButton)
        spotlightButton.describe("Toggle Focus Spotlight")
        spotlightButton.setAccessibilityIdentifier(AccessibilityID.ttsSpotlightButton)
        followButton.setAccessibilityIdentifier(AccessibilityID.ttsFollowButton)
        scrubber.setAccessibilityIdentifier(AccessibilityID.ttsScrubber)

        for button in [closeButton, backButton, playButton, forwardButton, explainButton, speedButton, spotlightButton, followButton] {
            button.target = self
        }
        closeButton.action = #selector(closeClicked)
        backButton.action = #selector(backClicked)
        playButton.action = #selector(playClicked)
        forwardButton.action = #selector(forwardClicked)
        explainButton.action = #selector(explainClicked)
        speedButton.action = #selector(speedClicked)
        spotlightButton.action = #selector(spotlightClicked)
        followButton.action = #selector(followClicked)

        scrubber.onScrub = { [weak self] fraction in
            guard let self else { return }
            self.timeLabel.stringValue = TTSTimeEstimator.formatElapsed(fraction * self.scrubber.duration)
            self.needsLayout = true
        }
        scrubber.onCommit = { [weak self] fraction, chapter in self?.onSeek?(fraction, chapter) }

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier(AccessibilityID.ttsPlayer)
        setAccessibilityLabel("Read Aloud player")
        apply(theme: .light)
        render(state)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func render(_ state: TTSEngineState) {
        self.state = state
        let status = state.statusDetail ?? ""
        statusLabel.stringValue = status
        statusLabel.isHidden = status.isEmpty
        scrubber.isHidden = !status.isEmpty
        timeLabel.isHidden = !status.isEmpty
        scrubber.toolTip = state.chapterTitle.isEmpty ? fallbackTitle : state.chapterTitle
        if !scrubber.isDragging {
            scrubber.duration = state.duration
            scrubber.chapterIndex = state.chapterIndex
            scrubber.fraction = state.progress
            timeLabel.stringValue = TTSTimeEstimator.formatElapsed(state.elapsed)
        }
        let playing = state.status == .playing
        playButton.symbol = playing ? "pause.fill" : "play.fill"
        playButton.describe(playing ? "Pause" : "Play")
        let suffix = state.rampEnabled ? "↗" : ""
        // An audiobook file has no sentences of its own to step by.
        backButton.symbol = skipsSeconds ? "gobackward.15" : "backward.end.fill"
        backButton.describe(skipsSeconds ? "Back 15 seconds" : state.mode == .pacer ? "Back a sentence (←)" : "Back a sentence")
        forwardButton.symbol = skipsSeconds ? "goforward.15" : "forward.end.fill"
        forwardButton.describe(skipsSeconds ? "Forward 15 seconds" : state.mode == .pacer ? "Forward a sentence (→)" : "Forward a sentence")
        if state.mode == .pacer {
            speedButton.title = "\(state.effectiveWPM) wpm\(suffix)"
            closeButton.describe("Close Silent Pacer (Esc)")
        } else {
            speedButton.title = TTSRateMapper.formatMultiplier(state.rate) + suffix
            closeButton.describe("Close Read Aloud (Esc)")
        }
        // Following the voice is the normal state, so its button shows only once the reader has scrolled away.
        followButton.isHidden = state.autoScrollEnabled
        spotlightButton.isOn = state.spotlightEnabled
        spotlightButton.describe(state.spotlightEnabled ? "Turn off Focus Spotlight" : "Turn on Focus Spotlight")
        speedButton.describe(state.mode == .pacer ? "Reading speed" : state.isUsingAudiobook ? "Playback speed & voice (Audiobook)" : "Playback speed & voice")
        spotlightButton.isHidden = !state.spotlightEnabled
        followButton.describe("Back to the voice")
        needsLayout = true
    }

    /// Drops a drag that will never see its mouse up, so the slider cannot stay frozen.
    func cancelScrubbing() { scrubber.cancelDrag() }

    func apply(theme: TTSPlayerTheme) {
        self.theme = theme
        let palette = theme.palette
        appearance = NSAppearance(named: theme == .dark ? .darkAqua : .aqua)
        effect.material = theme == .dark ? .hudWindow : .popover
        content.layer?.backgroundColor = palette.tint.cgColor
        content.layer?.borderColor = palette.border.cgColor
        layer?.shadowOpacity = palette.shadow
        statusLabel.textColor = palette.secondary
        timeLabel.textColor = palette.secondary
        scrubber.apply(active: palette.primary, inactive: palette.track)
        playButton.apply(foreground: palette.tint, hover: palette.hover, fill: palette.primary)
        closeButton.apply(foreground: palette.secondary, hover: palette.hover)
        for button in [backButton, forwardButton, speedButton, spotlightButton, followButton] {
            button.apply(foreground: palette.primary, hover: palette.hover)
        }
        explainButton.apply(foreground: palette.primary, hover: palette.hover)
        explainButton.outline = palette.border
    }

    override func layout() {
        super.layout()
        effect.frame = bounds
        content.frame = effect.bounds
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: Self.cornerRadius, cornerHeight: Self.cornerRadius, transform: nil)

        let tight = bounds.width < 380
        explainButton.title = tight ? "Explain" : "Explain this"
        let margin: CGFloat = 12
        let row: CGFloat = 10
        let spacing: CGFloat = tight ? 2 : 8
        var x = margin
        backButton.frame = NSRect(x: x, y: row + 2, width: 28, height: 28)
        x += 28 + spacing
        playButton.frame = NSRect(x: x, y: row, width: 32, height: 32)
        x += 32 + spacing
        forwardButton.frame = NSRect(x: x, y: row + 2, width: 28, height: 28)
        x += 28 + spacing + 4
        explainButton.frame = NSRect(x: x, y: row + 2, width: explainButton.titleWidth + (tight ? 14 : 22), height: 28)

        x = bounds.width - margin - 28
        closeButton.frame = NSRect(x: x, y: row + 2, width: 28, height: 28)
        let speedWidth = max(36, speedButton.titleWidth + 12)
        x -= speedWidth + 4
        speedButton.frame = NSRect(x: x, y: row + 3, width: speedWidth, height: 26)
        for button in [spotlightButton, followButton] where !button.isHidden {
            x -= 28 + 2
            button.frame = NSRect(x: x, y: row + 2, width: 28, height: 28)
        }

        let track: CGFloat = row + 32 + 7
        let inset = margin + 6
        let timeWidth = ceil(timeLabel.intrinsicContentSize.width)
        timeLabel.frame = NSRect(x: bounds.width - inset - timeWidth, y: track + 1, width: timeWidth, height: 16)
        scrubber.frame = NSRect(x: inset, y: track, width: max(0, timeLabel.frame.minX - 10 - inset), height: 18)
        statusLabel.frame = NSRect(x: inset - 2, y: track + 1, width: bounds.width - 2 * inset + 2, height: 16)
    }

    // MARK: - Actions

    @objc private func closeClicked() { onClose?() }
    private var skipsSeconds: Bool { state.mode == .audio && state.isUsingAudiobook }
    @objc private func backClicked() {
        if skipsSeconds { onSkip?(-15) } else { onStepSentence?(-1) }
    }
    @objc private func playClicked() { onPlayPause?() }
    @objc private func forwardClicked() {
        if skipsSeconds { onSkip?(15) } else { onStepSentence?(1) }
    }
    @objc private func explainClicked() { onExplain?() }
    @objc private func spotlightClicked() { onSetSpotlight?(!state.spotlightEnabled) }
    @objc private func followClicked() { onSetFollow?(!state.autoScrollEnabled) }

    @objc private func speedClicked() {
        let menu = makeSpeedMenu()
        menu.appearance = appearance
        // The location is the menu's top-left corner; keep the whole menu above the button.
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: speedButton.bounds.maxY + 6 + menu.size.height), in: speedButton)
    }

    func makeSpeedMenu() -> NSMenu {
        let menu = NSMenu(title: "Reading Mode & Speed")
        for mode in TTSReadingMode.allCases {
            let item = NSMenuItem(title: mode.label, action: #selector(modeChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = state.mode == mode ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())

        if state.mode == .pacer {
            for wpm in ReadingPacerTiming.wpmPresets {
                let item = NSMenuItem(title: "\(wpm) WPM", action: #selector(pacerWPMChosen(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = wpm
                item.state = state.baseWPM == wpm ? .on : .off
                menu.addItem(item)
            }
            menu.addItem(.separator())
            let rampToggle = NSMenuItem(
                title: "Speed Ramp (+15 WPM / 2 min)",
                action: #selector(rampToggled(_:)),
                keyEquivalent: ""
            )
            rampToggle.target = self
            rampToggle.state = state.rampEnabled ? .on : .off
            menu.addItem(rampToggle)

            let targets = NSMenu(title: "Ramp Target")
            for target in ReadingPacerTiming.pacerRampTargetPresets {
                let item = NSMenuItem(title: "\(target) WPM", action: #selector(pacerRampTargetChosen(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = target
                item.state = state.rampTargetWPM == target ? .on : .off
                targets.addItem(item)
            }
            let targetItem = NSMenuItem(title: "Ramp Target (\(state.rampTargetWPM) WPM)", action: nil, keyEquivalent: "")
            targetItem.submenu = targets
            menu.addItem(targetItem)
        } else {
            for preset in TTSSpeedPreset.allCases {
                let item = NSMenuItem(title: preset.label, action: #selector(speedChosen(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = preset.rawValue
                item.state = abs(preset.rawValue - state.baseRate) < 0.001 ? .on : .off
                menu.addItem(item)
            }
            menu.addItem(.separator())
            let rampToggle = NSMenuItem(
                title: "Speed Ramp (+0.05× / 2 min)",
                action: #selector(rampToggled(_:)),
                keyEquivalent: ""
            )
            rampToggle.target = self
            rampToggle.state = state.rampEnabled ? .on : .off
            menu.addItem(rampToggle)

            let targets = NSMenu(title: "Ramp Target")
            for target in ReadingPacerTiming.audioRampTargetPresets {
                let item = NSMenuItem(title: TTSRateMapper.formatMultiplier(target), action: #selector(audioRampTargetChosen(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = target
                item.state = abs(state.rampTargetRate - target) < 0.001 ? .on : .off
                targets.addItem(item)
            }
            let targetItem = NSMenuItem(title: "Ramp Target (\(TTSRateMapper.formatMultiplier(state.rampTargetRate)))", action: nil, keyEquivalent: "")
            targetItem.submenu = targets
            menu.addItem(targetItem)

            menu.addItem(.separator())
            let selectedVoiceID = state.isUsingAudiobook
                ? AudiobookVoiceSelection.identifier
                : KokoroVoiceCatalog.resolve(state.voiceIdentifier).id
            let voices = NSMenu(title: "Voice")
            voices.addItem(.sectionHeader(title: "Audiobook"))
            if state.isAudiobookAvailable {
                let label = state.audiobookLabel ?? "Audiobook"
                voices.addItem(voiceItem(label, identifier: AudiobookVoiceSelection.identifier, selectedID: selectedVoiceID))
            } else {
                let unavailable = NSMenuItem(title: "Audiobook (Not found for this book)", action: nil, keyEquivalent: "")
                unavailable.isEnabled = false
                voices.addItem(unavailable)
            }
            for group in KokoroVoiceCatalog.groups() {
                voices.addItem(.separator())
                voices.addItem(.sectionHeader(title: group.title))
                for voice in group.voices {
                    voices.addItem(voiceItem(voice.label, identifier: voice.id, selectedID: selectedVoiceID))
                }
            }
            let voice = NSMenuItem(title: "Voice", action: nil, keyEquivalent: "")
            voice.submenu = voices
            menu.addItem(voice)
        }

        menu.addItem(.separator())
        let spotlight = NSMenuItem(title: "Focus Spotlight", action: #selector(spotlightClicked), keyEquivalent: "")
        spotlight.target = self
        spotlight.state = state.spotlightEnabled ? .on : .off
        menu.addItem(spotlight)
        let follow = NSMenuItem(title: "Follow the Text", action: #selector(followClicked), keyEquivalent: "")
        follow.target = self
        follow.state = state.autoScrollEnabled ? .on : .off
        menu.addItem(follow)
        return menu
    }

    private func voiceItem(_ title: String, identifier: String, selectedID: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(voiceChosen(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = identifier
        item.state = identifier == selectedID ? .on : .off
        return item
    }

    @objc private func modeChosen(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let mode = TTSReadingMode(rawValue: raw) {
            onSelectMode?(mode)
        }
    }

    @objc private func speedChosen(_ sender: NSMenuItem) {
        if let rate = sender.representedObject as? Double { onSelectSpeed?(rate) }
    }

    @objc private func pacerWPMChosen(_ sender: NSMenuItem) {
        if let wpm = sender.representedObject as? Int { onSelectPacerWPM?(wpm) }
    }

    @objc private func rampToggled(_ sender: NSMenuItem) {
        onSetRampEnabled?(!state.rampEnabled)
    }

    @objc private func audioRampTargetChosen(_ sender: NSMenuItem) {
        if let target = sender.representedObject as? Double { onSelectRampTargetRate?(target) }
    }

    @objc private func pacerRampTargetChosen(_ sender: NSMenuItem) {
        if let target = sender.representedObject as? Int { onSelectRampTargetWPM?(target) }
    }

    @objc private func voiceChosen(_ sender: NSMenuItem) {
        onSelectVoice?(sender.representedObject as? String)
    }
}

/// Owns the pill's placement at the bottom of the reading pane and its transitions.
final class TTSPlayerHost {
    let view = TTSPlayerView(frame: .zero)
    private weak var pane: NSView?
    private var width: NSLayoutConstraint?
    private var bottom: NSLayoutConstraint?
    private var observer: NSObjectProtocol?
    private(set) var isVisible = false

    /// `pane` must be a plain container. An `NSSplitView` would arrange the pill as a pane
    /// and pin it top and bottom, which shrinks the window to the pill's height.
    init(pane: NSView) {
        assert(!(pane is NSSplitView), "The Read Aloud pill must float over the panes, not join the split view")
        self.pane = pane
        view.translatesAutoresizingMaskIntoConstraints = false
        pane.postsFrameChangedNotifications = true
        observer = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: pane, queue: .main) { [weak self] _ in
            self?.updateWidth()
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func setVisible(_ visible: Bool) {
        guard visible != isVisible else { return }
        isVisible = visible
        if visible {
            view.alphaValue = 0
            attach(offset: -10)
            pane?.layoutSubtreeIfNeeded()
            animate(duration: 0.18, timing: .easeOut, alpha: 1, offset: -20)
        } else {
            view.cancelScrubbing()
            animate(duration: 0.14, timing: .easeIn, alpha: 0, offset: -12) { [weak self] in
                guard let self, !self.isVisible else { return }
                self.view.removeFromSuperview()
            }
        }
    }

    /// Panes add views later (contact sheet), which would otherwise cover the pill.
    func bringToFront() {
        guard isVisible, let pane, pane.subviews.last !== view else { return }
        attach(offset: -20)
    }

    private func attach(offset: CGFloat) {
        guard let pane else { return }
        view.removeFromSuperview()
        pane.addSubview(view)
        let width = view.widthAnchor.constraint(equalToConstant: TTSPlayerView.width(forPane: pane.bounds.width))
        let bottom = view.bottomAnchor.constraint(equalTo: pane.bottomAnchor, constant: offset)
        NSLayoutConstraint.activate([
            width,
            bottom,
            view.heightAnchor.constraint(equalToConstant: TTSPlayerView.height),
            view.centerXAnchor.constraint(equalTo: pane.centerXAnchor),
        ])
        self.width = width
        self.bottom = bottom
    }

    private func updateWidth() {
        guard let pane else { return }
        width?.constant = TTSPlayerView.width(forPane: pane.bounds.width)
    }

    private func animate(duration: TimeInterval, timing: CAMediaTimingFunctionName, alpha: CGFloat, offset: CGFloat, completion: (() -> Void)? = nil) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            view.alphaValue = alpha
            bottom?.constant = offset
            completion?()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: timing)
            view.animator().alphaValue = alpha
            bottom?.animator().constant = offset
        } completionHandler: {
            completion?()
        }
    }
}

/// Flipped for top-down layout; keeps clicks on the pill away from the document.
private final class TTSPillContentView: NSView {
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

private final class TTSPillButton: NSControl {
    var symbol: String? { didSet { needsDisplay = true } }
    var title = "" {
        didSet {
            setAccessibilityValue(title)
            needsDisplay = true
        }
    }
    var isOn = false { didSet { needsDisplay = true } }
    /// A hairline edge, for a button whose words need to look pressable.
    var outline: NSColor? { didSet { needsDisplay = true } }
    private var fill: NSColor?
    private let pointSize: CGFloat
    private let weight: NSFont.Weight
    private let radius: CGFloat
    private var foreground = NSColor.labelColor
    private var hoverFill = NSColor.quaternaryLabelColor
    private var hovered = false
    private var pressed = false

    init(symbol: String?, pointSize: CGFloat, weight: NSFont.Weight, radius: CGFloat) {
        self.symbol = symbol
        self.pointSize = pointSize
        self.weight = weight
        self.radius = radius
        super.init(frame: .zero)
        focusRingType = .exterior
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private var titleAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.monospacedDigitSystemFont(ofSize: pointSize, weight: weight), .foregroundColor: foreground]
    }

    var titleWidth: CGFloat { ceil((title as NSString).size(withAttributes: titleAttributes).width) }

    func describe(_ text: String) {
        toolTip = text
        setAccessibilityLabel(text)
    }

    func apply(foreground: NSColor, hover: NSColor, fill: NSColor? = nil) {
        self.foreground = foreground
        self.fill = fill
        hoverFill = hover
        needsDisplay = true
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityPerformPress() -> Bool { sendAction(action, to: target) }
    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }
    override var canBecomeKeyView: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill() }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        pressed = true
        needsDisplay = true
    }

    /// Space presses the focused button under Full Keyboard Access.
    override func keyDown(with event: NSEvent) {
        guard event.keyCode == 49 else { return super.keyDown(with: event) }
        if !event.isARepeat { sendAction(action, to: target) }
    }

    override func mouseUp(with event: NSEvent) {
        pressed = false
        needsDisplay = true
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            sendAction(action, to: target)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        if let fill {
            fill.withAlphaComponent(hovered ? 0.90 : 1).setFill()
            shape.fill()
        } else if hovered || pressed || isOn {
            (isOn ? foreground.withAlphaComponent(hovered ? 0.18 : 0.12) : hoverFill).setFill()
            shape.fill()
            if isOn {
                foreground.setFill()
                NSBezierPath(roundedRect: NSRect(x: bounds.midX - 4, y: 2, width: 8, height: 2), xRadius: 1, yRadius: 1).fill()
            }
        }
        if let outline {
            outline.setStroke()
            let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
            edge.lineWidth = 1
            edge.stroke()
        }
        let alpha: CGFloat = pressed ? 0.6 : 1
        if let symbol {
            let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
                .applying(NSImage.SymbolConfiguration(paletteColors: [foreground]))
            guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: toolTip)?.withSymbolConfiguration(configuration) else { return }
            let size = image.size
            let rect = NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
        } else {
            let size = (title as NSString).size(withAttributes: titleAttributes)
            (title as NSString).draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: titleAttributes)
        }
    }
}

/// A slim seek track: click anywhere or drag; the seek commits on mouse up.
private final class TTSScrubberControl: NSControl {
    var fraction: Double = 0 { didSet { needsDisplay = true } }
    var duration: TimeInterval = 0
    /// The chapter the track shows. Both it and `duration` hold still during a drag.
    var chapterIndex = 0
    private(set) var isDragging = false
    var onScrub: ((Double) -> Void)?
    var onCommit: ((Double, Int) -> Void)?
    private var activeColor = NSColor.labelColor
    private var inactiveColor = NSColor.quaternaryLabelColor

    func apply(active: NSColor, inactive: NSColor) {
        activeColor = active
        inactiveColor = inactive
        needsDisplay = true
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { "Position in chapter" }
    override func accessibilityValue() -> Any? { TTSTimeEstimator.formatElapsed(fraction * duration) }
    override func accessibilityPerformIncrement() -> Bool { nudge(0.05) }
    override func accessibilityPerformDecrement() -> Bool { nudge(-0.05) }

    private func nudge(_ delta: Double) -> Bool {
        onCommit?(min(max(fraction + delta, 0), 1), chapterIndex)
        return true
    }

    /// Ends a drag without committing it.
    func cancelDrag() {
        isDragging = false
        needsDisplay = true
    }

    private let largestThumb: CGFloat = 13

    private func track(_ event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        let span = max(bounds.width - largestThumb, 1)
        fraction = Double(min(max((x - largestThumb / 2) / span, 0), 1))
        onScrub?(fraction)
    }

    override func mouseDown(with event: NSEvent) {
        isDragging = true
        track(event)
    }

    override func mouseDragged(with event: NSEvent) {
        if isDragging { track(event) }
    }

    override func mouseUp(with event: NSEvent) {
        guard isDragging else { return }
        track(event)
        isDragging = false
        needsDisplay = true
        onCommit?(fraction, chapterIndex)
    }

    override func draw(_ dirtyRect: NSRect) {
        let thumb: CGFloat = isDragging ? largestThumb : 11
        let line = NSRect(x: 0, y: bounds.midY - 1.25, width: bounds.width, height: 2.5)
        // The thumb stays inside the control at both ends.
        let center = largestThumb / 2 + CGFloat(fraction) * (bounds.width - largestThumb)
        inactiveColor.setFill()
        NSBezierPath(roundedRect: line, xRadius: 1.25, yRadius: 1.25).fill()
        activeColor.setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: line.minY, width: center, height: line.height), xRadius: 1.25, yRadius: 1.25).fill()
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
        shadow.shadowBlurRadius = 1.5
        shadow.set()
        NSBezierPath(ovalIn: NSRect(x: center - thumb / 2, y: bounds.midY - thumb / 2, width: thumb, height: thumb)).fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}
