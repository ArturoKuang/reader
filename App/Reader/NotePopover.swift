import AppKit
import ReaderCore
import SwiftUI

/// A single pane-anchored note editor per window. It stays open during reading
/// and retains the existing session edit token, including blank-draft cleanup.
final class NotePopoverController: NSObject, NSTextViewDelegate, NSTextFieldDelegate {
    private static let baseHeight: CGFloat = 160
    private let card = NoteCardSurface(frame: NSRect(x: 0, y: 0, width: 364, height: NotePopoverController.baseHeight))
    private let title = NSTextField(labelWithString: "My note")
    private let closeButton = NSButton()
    private let more = NSButton()
    private let edit = NoteEditButton()
    private var editing = false
    /// The question this note answers, when it has one.
    private let question = NSTextField()
    private var questionHeight: NSLayoutConstraint?
    private let linked = NSStackView()
    private var linkedHeight: NSLayoutConstraint?
    private let connect = NSButton(title: "Connect", target: nil, action: nil)
    /// Links to other notes. They end the note's text on disk and are shown as rows here.
    private var connections: [NoteConnection] = []
    private var connected: [EarlierNote] = []
    private(set) var connectPopover: NSPopover?
    private var measuredWidth: CGFloat?
    private weak var host: NSView?
    private var passage: NSRect?
    private var marginX: Double?
    private var bottomInset: CGFloat = 0
    private var below = true
    private var preferredHeight = NotePopoverController.baseHeight
    private(set) var presentation = 0
    var stopTracking: (() -> Void)?
    var onLayout: ((CGFloat) -> Void)?
    var spaceBelow: CGFloat { below && !card.isHidden ? card.frame.height + 16 : 0 }
    private let textView = PlaceholderTextView()
    private let saved = NSTextField(labelWithString: "Saved")
    private let location = NSTextField(labelWithString: "")
    private let completion = NSStackView()
    private let colors = NSStackView()
    private let footer = NSStackView()
    private let draftTray = NSView()
    private let draftTrayDivider = NSBox()
    private let draftStatusStack = NSStackView()
    private let draftButton = NSButton(title: "Draft", target: nil, action: nil)
    private var draftTrayHeightConstraint: NSLayoutConstraint?
    private var draftBottomConstraint: NSLayoutConstraint?
    private var swatches: [SwatchControl] = []
    private var savedTimer: Timer?
    private weak var session: ReaderSession?
    private var annotationID: String?
    private var token: NoteEditToken?
    private var choices: [Concept] = []
    private var choiceIndex = 0
    private var suppressChange = false
    private var suggestionState: NoteSuggestionState = .hidden
    private var currentDraftText = ""

    override init() {
        super.init()
        build()
        card.onAppearanceChange = { [weak self] in self?.applyPalette() }
    }

    func show(
        id: String, token: NoteEditToken, session: ReaderSession, relativeTo rect: NSRect,
        of view: NSView, bottomInset: CGFloat, marginX: Double?
    ) {
        host = view
        self.marginX = marginX
        self.bottomInset = bottomInset
        passage = rect
        self.session = session
        annotationID = id
        self.token = token
        let item = session.annotation(matching: id)
        title.stringValue = item?.ai == true ? "AI note" : "My note"
        suppressChange = true
        let text = NoteText(item?.body ?? "")
        textView.string = text.words
        question.stringValue = text.question ?? ""
        connections = text.connections
        showConnected([])
        textView.placeholder = "Write a note…"
        location.stringValue = item?.page.map { "p. \($0)" } ?? item?.section ?? ""
        updateSwatches(selected: item?.color ?? session.package.state.lastHighlightColor)
        let hasQuote = !(item?.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        draftButton.isHidden = !(session.settings.suggestedNotes && hasQuote)
        setEditing(textView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        applySuggestionState(.hidden)
        loadConnected()
        suppressChange = false
        savedTimer?.invalidate()
        saved.isHidden = true
        hideCompletion()
        let center = (view.window?.windowController as? ReaderWindowController)?.paneHost.view
        (center ?? view.superview ?? view).addSubview(card, positioned: .above, relativeTo: nil)
        applyPalette()
        reposition()
        card.layoutSubtreeIfNeeded()
        textView.scrollRangeToVisible(NSRange(location: 0, length: 0))
        card.unfold(opening: true, below: below)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.token == token, self.editing, !self.card.isHidden else { return }
            self.textView.window?.makeFirstResponder(self.textView)
        }
    }

    /// Keep one text view so selection, VoiceOver, direct typing and undo all
    /// continue to work when the writing tools appear.
    private func setEditing(_ value: Bool) {
        editing = value
        measuredWidth = nil
        edit.title = value ? "Save" : "Edit"
        edit.setAccessibilityLabel(value ? "Save note" : "Edit note")
        edit.toolTip = value ? "Save and keep this note open" : "Edit this note"
        let item = session.flatMap { annotationID.flatMap($0.annotation(matching:)) }
        colors.isHidden = !value || item?.highlight == nil
        footer.isHidden = !value
        connect.isHidden = value
        question.isEditable = value
        question.isSelectable = value
        question.isHidden = !value && question.stringValue.isEmpty
        questionHeight?.constant = question.isHidden ? 0 : 20
        preferredHeight = Self.baseHeight + extraHeight
    }

    /// The rows that come and go around the note's own words.
    private var extraHeight: CGFloat {
        (draftTrayHeightConstraint?.constant ?? 0) + (questionHeight?.constant ?? 0) + (linkedHeight?.constant ?? 0)
    }

    private var draft: NoteText { NoteText(question: question.stringValue, words: textView.string, connections: connections) }

    // MARK: - Connected notes

    /// This note as the other notes see it. Nil until it says something.
    private func asEarlierNote() -> EarlierNote? {
        guard let session, let id = annotationID, let noteID = session.annotation(matching: id)?.note?.id else { return nil }
        return session.earlierNotes.first { $0.id == noteID }
    }

    private func loadConnected() {
        guard let session, let token, let note = asEarlierNote() else { return showConnected([]) }
        NoteShelf.shared.all(with: session) { [weak self] notes in
            guard let self, self.token == token else { return }
            self.showConnected(notes.connected(to: note))
            self.reposition()
        }
    }

    private func showConnected(_ notes: [EarlierNote]) {
        connected = notes
        linked.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, note) in notes.prefix(3).enumerated() {
            let row = NSButton(title: "", target: self, action: #selector(peekConnected(_:)))
            row.tag = index
            row.isBordered = false
            row.lineBreakMode = .byTruncatingTail
            row.alignment = .left
            row.image = NSImage(systemSymbolName: "arrow.left.and.right", accessibilityDescription: nil)
            row.imagePosition = .imageLeading
            row.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10, weight: .medium)
            row.contentTintColor = HelpInk.ownMuted
            row.attributedTitle = NSAttributedString(string: " " + note.body.split(whereSeparator: \.isWhitespace).joined(separator: " "), attributes: [
                .font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: HelpInk.ownText,
            ])
            row.toolTip = "\(note.bookTitle): \(note.body)"
            row.setAccessibilityLabel("Connected note in \(note.bookTitle): \(note.body)")
            row.setAccessibilityIdentifier(AccessibilityID.notePopoverConnectedNote)
            row.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            row.heightAnchor.constraint(equalToConstant: 22).isActive = true
            linked.addArrangedSubview(row)
        }
        linkedHeight?.constant = CGFloat(min(notes.count, 3)) * 22
        measuredWidth = nil
        preferredHeight = Self.baseHeight + extraHeight
    }

    @objc private func peekConnected(_ sender: NSButton) {
        guard connected.indices.contains(sender.tag), let window = card.window?.windowController as? ReaderWindowController,
              let pane = window.activePaneController else { return }
        window.peek(connected[sender.tag], in: pane, relativeTo: sender.bounds, of: sender)
    }

    @objc private func chooseConnection(_ sender: NSButton) {
        guard let session, let token, let note = asEarlierNote() else { return }
        NoteShelf.shared.all(with: session) { [weak self] notes in
            guard let self, self.token == token else { return }
            let list = ConnectList(
                notes: notes.filter { $0.word == nil && $0.address != note.address }, here: session.fingerprint,
                connected: Set(notes.connected(to: note).map(\.address)),
                toggle: { [weak self] in self?.toggleConnection($0) ?? false }
            )
            let popover = NSPopover()
            popover.behavior = .transient
            popover.contentViewController = NSHostingController(rootView: list)
            self.connectPopover = popover
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
        }
    }

    private func toggleConnection(_ other: EarlierNote) -> Bool {
        guard let session, let token, let note = asEarlierNote() else { return false }
        if let back = other.connections.first(where: { $0.id == note.address }) {
            // The link is written in the other note, and only the book that is open can be changed.
            guard other.fingerprint == note.fingerprint else {
                session.showToast("Open “\(other.bookTitle)” to disconnect this one")
                return false
            }
            session.disconnect(other.id, from: back)
        }
        let own = connections.contains { $0.id == other.address }
        if own || !other.connections.contains(where: { $0.id == note.address }) {
            connections = draft.toggling(NoteConnection(to: other)).connections
            session.queueNoteBody(token, body: draft.markdown)
            session.flushNoteBodies()
        }
        loadConnected()
        return true
    }

    @objc private func toggleEditing() {
        guard token != nil else { return }
        if editing {
            guard !textView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                closeCard()
                return
            }
            hideCompletion()
            session?.flushNoteBodies()
            returnFocusToHost()
        }
        setEditing(!editing)
        reposition()
        card.layoutSubtreeIfNeeded()
        if editing {
            textView.window?.makeFirstResponder(textView)
        } else {
            textView.scrollRangeToVisible(NSRange(location: 0, length: 0))
        }
    }

    func activeID(in view: NSView) -> String? { host === view ? annotationID : nil }

    /// A click in an editor spanning a split divider belongs to its source pane.
    func ownerPoint(at windowPoint: NSPoint) -> NSPoint? {
        guard let host, !card.isHidden, card.bounds.contains(card.convert(windowPoint, from: nil)) else { return nil }
        return host.convert(NSPoint(x: host.bounds.midX, y: host.bounds.midY), to: nil)
    }

    func updateAnchor(_ rect: NSRect?, in view: NSView, bottomInset: CGFloat, marginX: Double? = nil) {
        guard host === view, token != nil else { return }
        passage = rect
        self.marginX = marginX
        updateViewport(bottomInset: bottomInset)
    }

    func updateViewport(bottomInset: CGFloat) {
        self.bottomInset = bottomInset
        reposition()
    }

    private func reposition() {
        guard let host, let parent = card.superview, let window = parent.window else { return }
        var center = host.convert(parent.visibleRect, from: parent).intersection(host.convert(window.contentLayoutRect, from: nil))
        center.size.height = max(0, center.height - bottomInset)
        if !host.isFlipped { center.origin.y += bottomInset }
        let viewport = host.visibleRect.intersection(center)
        guard let passage, var placement = NoteCardPlacement.place(
            anchor: passage, viewport: viewport, flipped: host.isFlipped, preferredHeight: preferredHeight,
            fallback: center, marginX: marginX
        ) else {
            guard !card.isHidden else { return }
            returnFocusToHost()
            card.isHidden = true
            session?.flushNoteBodies()
            return
        }
        if !editing, measuredWidth != placement.frame.width {
            measuredWidth = placement.frame.width
            // Match the scroll view margins, text inset and line fragment padding.
            let width = placement.frame.width - 16 - textView.textContainerInset.width * 2
                - (textView.textContainer?.lineFragmentPadding ?? 5) * 2
            let body = textView.attributedString().boundingRect(
                with: NSSize(width: width, height: 192), options: [.usesLineFragmentOrigin, .usesFontLeading]
            )
            preferredHeight = min(320, max(84, ceil(body.height) + 82 + extraHeight))
            if let fitted = NoteCardPlacement.place(
                anchor: passage, viewport: viewport, flipped: host.isFlipped, preferredHeight: preferredHeight,
                fallback: center, marginX: marginX
            ) { placement = fitted }
        }
        below = placement.below
        let next = host.convert(placement.frame, to: parent)
        let compact = next.width < 272
        if (footer.orientation == .vertical) != compact {
            footer.orientation = compact ? .vertical : .horizontal
            footer.alignment = compact ? .trailing : .centerY
            footer.spacing = compact ? 0 : 8
            colors.spacing = compact ? 2 : 4
        }
        if card.frame != next { card.frame = next }
        card.point(to: card.convert(passage.intersection(viewport), from: host), below: below)
        card.isHidden = false
        onLayout?(spaceBelow)
    }

    private func returnFocusToHost() {
        guard let window = card.window, let focused = window.firstResponder as? NSView,
              focused.isDescendant(of: card) else { return }
        window.makeFirstResponder(host)
    }

    func applyPalette() {
        guard session != nil else { return }
        card.effectiveAppearance.performAsCurrentDrawingAppearance {
            let palette = ReaderCardPalette.note
            card.style(palette)
            title.textColor = palette.ink
            for field in [location, saved, question] { field.textColor = HelpInk.ownMuted }
            for button in [edit, connect, more, closeButton, draftButton] { button.contentTintColor = palette.ink }
            textView.textColor = palette.ink
            textView.insertionPointColor = palette.ink
            textView.needsDisplay = true
        }
    }

    private func updateSwatches(selected color: Int) {
        for swatch in swatches { swatch.checked = swatch.tag == color }
    }

    @discardableResult
    func handleEscape() -> Bool {
        guard token != nil, !card.isHidden else { return false }
        if !completion.isHidden { hideCompletion() } else { closeCard() }
        return true
    }

    @objc private func closeCard() {
        finishEdit()
        closeNow(animated: true)
    }

    func toggleOff(id: String, in view: NSView) -> Bool {
        guard activeID(in: view) == id, !card.isHidden else { return false }
        closeCard()
        return true
    }

    /// Saves the open note and closes before returning.
    func closeIfShown() {
        finishEdit()
        closeNow(animated: false)
    }

    /// Closes without saving when this editor's note was removed or replaced.
    func dismiss(ifEditing tokens: [NoteEditToken]) {
        guard let token, tokens.contains(token) else { return }
        self.token = nil
        annotationID = nil
        savedTimer?.invalidate()
        session?.cancelNoteSuggestion()
        closeNow(animated: false)
    }

    private func finishEdit() {
        guard let token else { return }
        savedTimer?.invalidate()
        session?.cancelNoteSuggestion()
        self.token = nil
        annotationID = nil
        session?.endNoteEdit(token)
    }

    private func closeNow(animated: Bool) {
        presentation += 1
        connectPopover?.close()
        onLayout = nil
        stopTracking?()
        stopTracking = nil
        returnFocusToHost()
        host = nil
        session = nil
        if animated {
            card.unfold(opening: false, below: below)
        } else {
            card.cancelTransition()
            card.removeFromSuperview()
        }
    }

    private func build() {
        let root = card
        root.wantsLayer = true
        root.layer?.masksToBounds = false
        root.setAccessibilityIdentifier(AccessibilityID.notePopover)
        root.setAccessibilityLabel("Note editor")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.translatesAutoresizingMaskIntoConstraints = false
        edit.isBordered = false
        edit.font = .systemFont(ofSize: 12, weight: .semibold)
        edit.setAccessibilityIdentifier(AccessibilityID.notePopoverEditButton)
        edit.target = self
        edit.action = #selector(toggleEditing)
        edit.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(edit)
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close note")
        closeButton.isBordered = false
        closeButton.toolTip = "Close Note (Esc)"
        closeButton.setAccessibilityIdentifier(AccessibilityID.notePopoverCloseButton)
        closeButton.setAccessibilityLabel("Close note")
        closeButton.target = self
        closeButton.action = #selector(closeCard)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(title)
        root.addSubview(closeButton)
        colors.orientation = .horizontal
        colors.spacing = 4
        colors.translatesAutoresizingMaskIntoConstraints = false
        colors.setContentCompressionResistancePriority(.required, for: .horizontal)
        colors.setContentHuggingPriority(.required, for: .horizontal)
        for index in 1...6 {
            let swatch = SwatchControl(side: 22, dot: 15)
            swatch.translatesAutoresizingMaskIntoConstraints = false
            swatch.tag = index
            if let rgb = HighlightPalette.rgb(index) {
                swatch.fill = NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
            }
            let name = HighlightCallout.name(for: index).capitalized
            swatch.toolTip = "Highlight \(name)"
            swatch.setAccessibilityIdentifier(AccessibilityID.noteColor(index))
            swatch.setAccessibilityLabel("Highlight \(name)")
            swatch.target = self
            swatch.action = #selector(recolor(_:))
            swatches.append(swatch)
            colors.addArrangedSubview(swatch)
        }
        question.isBordered = false
        question.drawsBackground = false
        question.focusRingType = .none
        question.font = .systemFont(ofSize: 13)
        question.lineBreakMode = .byTruncatingTail
        question.placeholderString = "Your question, if you have one"
        question.delegate = self
        question.setAccessibilityIdentifier(AccessibilityID.notePopoverQuestionField)
        question.setAccessibilityLabel("Your question")
        question.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(question)
        linked.orientation = .vertical
        linked.alignment = .leading
        linked.spacing = 0
        linked.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(linked)
        connect.isBordered = false
        connect.font = .systemFont(ofSize: 12, weight: .semibold)
        connect.toolTip = "Connect this note to another one"
        connect.setAccessibilityIdentifier(AccessibilityID.notePopoverConnectButton)
        connect.target = self
        connect.action = #selector(chooseConnection(_:))
        connect.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(connect)
        location.font = .systemFont(ofSize: 11, weight: .regular)
        location.textColor = .secondaryLabelColor
        location.lineBreakMode = .byTruncatingTail
        location.maximumNumberOfLines = 1
        location.alignment = .left
        location.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        location.setContentHuggingPriority(.defaultLow, for: .horizontal)
        location.translatesAutoresizingMaskIntoConstraints = false
        // Content and viewport must start at the same width. Starting with a zero-width
        // scroll view adds the initial document width to each line when it autoresizes.
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: card.frame.width - 16, height: 84))
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        textView.frame = NSRect(origin: .zero, size: scroll.contentSize)
        textView.isRichText = false
        textView.font = .systemFont(ofSize: 15)
        textView.drawsBackground = false
        textView.textColor = .labelColor
        textView.insertionPointColor = .controlAccentColor
        textView.textContainerInset = NSSize(width: 4, height: 6)
        textView.delegate = self
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityIdentifier(AccessibilityID.notePopoverEditor)
        textView.setAccessibilityLabel("Note text")
        scroll.documentView = textView
        completion.orientation = .vertical
        completion.alignment = .leading
        completion.translatesAutoresizingMaskIntoConstraints = false
        completion.isHidden = true
        saved.font = .systemFont(ofSize: 11)
        saved.textColor = .secondaryLabelColor
        saved.translatesAutoresizingMaskIntoConstraints = false
        saved.isHidden = true
        saved.setAccessibilityIdentifier(AccessibilityID.notePopoverSavedLabel)

        draftTray.translatesAutoresizingMaskIntoConstraints = false
        draftTray.isHidden = true
        draftTray.setAccessibilityIdentifier(AccessibilityID.notePopoverDraftTray)
        draftTrayDivider.boxType = .separator
        draftTrayDivider.translatesAutoresizingMaskIntoConstraints = false
        draftStatusStack.orientation = .vertical
        draftStatusStack.alignment = .leading
        draftStatusStack.spacing = 6
        draftStatusStack.translatesAutoresizingMaskIntoConstraints = false
        draftTray.addSubview(draftTrayDivider)
        draftTray.addSubview(draftStatusStack)
        // The hidden tray collapses to zero, leaving no room for stack padding.
        draftBottomConstraint = draftStatusStack.bottomAnchor.constraint(lessThanOrEqualTo: draftTray.bottomAnchor, constant: -4)
        NSLayoutConstraint.activate([
            draftTrayDivider.leadingAnchor.constraint(equalTo: draftTray.leadingAnchor),
            draftTrayDivider.trailingAnchor.constraint(equalTo: draftTray.trailingAnchor),
            draftTrayDivider.topAnchor.constraint(equalTo: draftTray.topAnchor),
            draftStatusStack.leadingAnchor.constraint(equalTo: draftTray.leadingAnchor, constant: 12),
            draftStatusStack.trailingAnchor.constraint(equalTo: draftTray.trailingAnchor, constant: -12),
            draftStatusStack.topAnchor.constraint(equalTo: draftTrayDivider.bottomAnchor, constant: 6),
        ])

        draftButton.isBordered = false
        draftButton.font = .systemFont(ofSize: 11, weight: .medium)
        draftButton.contentTintColor = .secondaryLabelColor
        draftButton.toolTip = "Draft a short reading note with AI"
        draftButton.setAccessibilityIdentifier(AccessibilityID.notePopoverDraftButton)
        draftButton.setAccessibilityLabel("Draft note with AI")
        draftButton.target = self
        draftButton.action = #selector(triggerDraft(_:))
        draftButton.translatesAutoresizingMaskIntoConstraints = false
        draftButton.isHidden = true

        more.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "Note actions")
        more.toolTip = "More note actions"
        more.bezelStyle = .inline
        more.isBordered = false
        more.contentTintColor = .secondaryLabelColor
        more.setAccessibilityIdentifier(AccessibilityID.notePopoverMoreButton)
        more.setAccessibilityLabel("Note Actions")
        more.target = self
        more.action = #selector(showMenu(_:))
        more.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(colors)
        root.addSubview(location)
        root.addSubview(scroll)
        root.addSubview(completion)
        root.addSubview(draftTray)
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 8
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.addArrangedSubview(draftButton)
        footer.addArrangedSubview(saved)
        root.addSubview(footer)
        root.addSubview(more)
        let trayHeight = draftTray.heightAnchor.constraint(equalToConstant: 0)
        draftTrayHeightConstraint = trayHeight
        let questionRow = question.heightAnchor.constraint(equalToConstant: 0)
        questionHeight = questionRow
        let linkedRows = linked.heightAnchor.constraint(equalToConstant: 0)
        linkedHeight = linkedRows
        NSLayoutConstraint.activate([
            question.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 17),
            question.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -15),
            question.topAnchor.constraint(equalTo: closeButton.bottomAnchor, constant: 1),
            questionRow,
            linked.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 15),
            linked.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -15),
            linked.bottomAnchor.constraint(equalTo: draftTray.topAnchor, constant: -2),
            linkedRows,
            connect.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 15),
            connect.centerYAnchor.constraint(equalTo: root.bottomAnchor, constant: -19),
            connect.heightAnchor.constraint(equalToConstant: 28),
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 17),
            title.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            location.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: 8),
            location.trailingAnchor.constraint(equalTo: edit.leadingAnchor, constant: -4),
            location.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            edit.trailingAnchor.constraint(equalTo: more.leadingAnchor),
            edit.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            edit.widthAnchor.constraint(equalToConstant: 40),
            edit.heightAnchor.constraint(equalToConstant: 28),
            closeButton.topAnchor.constraint(equalTo: root.topAnchor, constant: 5),
            closeButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -7),
            closeButton.widthAnchor.constraint(equalToConstant: 30),
            closeButton.heightAnchor.constraint(equalToConstant: 30),
            more.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor),
            more.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            more.widthAnchor.constraint(equalToConstant: 28),
            more.heightAnchor.constraint(equalToConstant: 28),
            colors.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 11),
            colors.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -9),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: question.bottomAnchor),
            scroll.bottomAnchor.constraint(equalTo: linked.topAnchor, constant: -2),
            completion.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            completion.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            completion.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            draftTray.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            draftTray.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            draftTray.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -36),
            trayHeight,
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -15),
            footer.centerYAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
        ])
    }

    func textDidChange(_ notification: Notification) {
        guard !suppressChange, let token else { return }
        if !editing {
            // Ending field editing can report a final change after Save.
            if let id = annotationID, let body = session?.annotation(matching: id)?.body, NoteText(body).words == textView.string { return }
            setEditing(true)
            reposition()
        }
        session?.queueNoteBody(token, body: draft.markdown)
        markSaving()
        updateCompletion()
        textView.needsDisplay = true
    }

    func controlTextDidChange(_ notification: Notification) {
        // A question alone is not a note yet.
        guard !suppressChange, let token, textView.string.contains(where: { !$0.isWhitespace }) else { return }
        session?.queueNoteBody(token, body: draft.markdown)
        markSaving()
    }

    func control(_ control: NSControl, textView field: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(NSResponder.insertNewline(_:)) || command == #selector(NSResponder.insertTab(_:)) else { return false }
        textView.window?.makeFirstResponder(textView)
        return true
    }

    /// "Saving…" while typing is pending, then "Saved" once the session has flushed it.
    private func markSaving() {
        saved.stringValue = "Saving…"
        saved.isHidden = false
        savedTimer?.invalidate()
        let timer = Timer(timeInterval: 0.35, repeats: false) { [weak self] _ in
            self?.saved.stringValue = "Saved"
        }
        RunLoop.main.add(timer, forMode: .common)
        savedTimer = timer
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if !completion.isHidden {
            if commandSelector == #selector(NSResponder.moveDown(_:)) {
                choiceIndex = min(choiceIndex + 1, max(choices.count - 1, 0))
                updateCompletion()
                return true
            }
            if commandSelector == #selector(NSResponder.moveUp(_:)) {
                choiceIndex = max(choiceIndex - 1, 0)
                updateCompletion()
                return true
            }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) || commandSelector == #selector(NSResponder.insertTab(_:)) {
                insertChoice()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                hideCompletion()
                return true
            }
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            closeCard()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)), NSApp.currentEvent?.modifierFlags.contains(.command) == true {
            closeCard()
            return true
        }
        return false
    }

    @objc private func recolor(_ sender: SwatchControl) {
        guard let id = annotationID, let session, session.annotation(matching: id)?.highlight != nil else { return }
        // Recoloring changes only the highlight, so the open note keeps its typing.
        session.recolorAnnotation(id: id, color: sender.tag)
        updateSwatches(selected: sender.tag)
    }

    @objc private func showMenu(_ sender: NSButton) {
        let menu = NSMenu()
        let annotation = session.flatMap { annotationID.flatMap($0.annotation(matching:)) }
        if let annotation, !annotation.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            menu.addItem(item("Ask About Passage…", #selector(askAboutPassage)))
            if !editing, !draftButton.isHidden {
                menu.addItem(item("Draft Note with AI…", #selector(triggerDraft(_:))))
            }
            menu.addItem(.separator())
        }
        menu.addItem(item("Copy Link", #selector(copyLink)))
        if session?.usesVault == true {
            menu.addItem(item("Reveal in Obsidian", #selector(reveal)))
        }
        if let id = annotationID, let session {
            LearningMenuHelpers.appendNoteMenuItems(to: menu, annotationID: id, session: session, onCheck: { [weak self] in self?.closeIfShown() })
        }
        if annotation?.highlight == nil {
            // A standalone note: removing it is the only removal.
            if annotation?.hasNote == true { menu.addItem(item("Remove Note", #selector(removeBoth))) }
        } else {
            if annotation?.hasNote == true {
                menu.addItem(item("Remove Note", #selector(removeNote)))
                menu.addItem(item("Remove Highlight & Note", #selector(removeBoth)))
            } else {
                menu.addItem(item("Remove Highlight", #selector(removeBoth)))
            }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
    }

    @objc private func askAboutPassage() {
        guard let session, let id = annotationID, let item = session.annotation(matching: id),
              !item.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        // Pin this note's source, even if the reader has made a new selection.
        // Leave the question untouched and wait for the reader to send it.
        let position = item.readingPosition
        session.openAskAI(pinSelection: SelectionContext(
            text: item.quote, page: item.page, cfi: item.cfi, section: item.section,
            prefix: position.prefix ?? "", suffix: position.suffix ?? "",
            sentence: item.quote, rects: item.rects, ttsStart: nil
        ))
    }

    @objc private func copyLink() {
        guard let session, let id = annotationID, let item = session.annotation(matching: id) else { return }
        let link = ReaderLink(path: session.bookURL.path, location: item.cfi ?? item.page.map { "page=\($0)" }, id: item.id)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link.url, forType: .string)
    }

    @objc private func reveal() { session?.revealInObsidian(id: annotationID) }
    @objc private func removeNote() {
        if let id = annotationID { session?.removeNoteOnly(id: id) }
        closeIfShown()
    }
    @objc private func removeBoth() {
        if let id = annotationID { session?.removeAnnotationCompletely(id: id) }
        closeIfShown()
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private func updateCompletion() {
        guard session?.usesVault == true, let session else { hideCompletion(); return }
        let cursor = textView.selectedRange().location
        let prefix = (textView.string as NSString).substring(to: min(cursor, (textView.string as NSString).length))
        guard let range = prefix.range(of: "[[", options: .backwards) else { hideCompletion(); return }
        let query = String(prefix[range.upperBound...])
        if query.contains("]]") { hideCompletion(); return }
        choices = Array(ConceptsFile.autocomplete(prefix: query, concepts: session.concepts).prefix(6))
        choiceIndex = min(choiceIndex, max(choices.count - 1, 0))
        completion.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard !choices.isEmpty else { hideCompletion(); return }
        for (index, concept) in choices.enumerated() {
            let button = NSButton(title: concept.wiki, target: self, action: #selector(chooseConcept(_:)))
            button.tag = index
            button.bezelStyle = .inline
            button.alignment = .left
            if index == choiceIndex { button.contentTintColor = .controlAccentColor }
            completion.addArrangedSubview(button)
        }
        completion.isHidden = false
    }

    @objc private func chooseConcept(_ sender: NSButton) {
        choiceIndex = sender.tag
        insertChoice()
    }

    private func insertChoice() {
        guard choices.indices.contains(choiceIndex) else { return }
        let concept = choices[choiceIndex]
        session?.vaultBridge?.insertConcept(concept)
        let cursor = textView.selectedRange().location
        let whole = textView.string as NSString
        let prefix = whole.substring(to: min(cursor, whole.length))
        guard let range = prefix.range(of: "[[", options: .backwards) else { return }
        let start = prefix.distance(from: prefix.startIndex, to: range.lowerBound)
        textView.insertText(concept.wiki, replacementRange: NSRange(location: start, length: cursor - start))
        hideCompletion()
    }

    private func hideCompletion() {
        completion.isHidden = true
        choices = []
    }

    // MARK: - Opt-in AI Draft Tray

    @objc private func triggerDraft(_ sender: Any?) {
        guard let session, let token, let id = annotationID, let item = session.annotation(matching: id) else { return }
        if !editing { setEditing(true) }
        session.suggestNote(quote: item.quote, page: item.page, section: item.section) { [weak self] state in
            guard let self, self.token == token else { return }
            self.applySuggestionState(state)
        }
    }

    @objc private func cancelDraft(_ sender: Any?) {
        session?.cancelNoteSuggestion()
        applySuggestionState(.hidden)
    }

    @objc private func dismissDraft(_ sender: Any?) {
        applySuggestionState(.hidden)
    }

    @objc private func insertDraft(_ sender: Any?) {
        applyDraft(mode: .insert)
    }

    @objc private func appendDraft(_ sender: Any?) {
        applyDraft(mode: .append)
    }

    @objc private func replaceWithDraft(_ sender: Any?) {
        applyDraft(mode: .replace)
    }

    private enum DraftApplyMode { case insert, append, replace }

    private func applyDraft(mode: DraftApplyMode) {
        let draft = currentDraftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.isEmpty else { return }
        let existing = textView.string
        let next: String
        switch mode {
        case .insert, .replace:
            next = draft
        case .append:
            let trimmedExisting = existing.trimmingCharacters(in: .whitespacesAndNewlines)
            next = trimmedExisting.isEmpty ? draft : "\(existing)\n\n\(draft)"
        }
        let fullRange = NSRange(location: 0, length: (existing as NSString).length)
        textView.insertText(next, replacementRange: fullRange)
        applySuggestionState(.hidden)
        textView.window?.makeFirstResponder(textView)
    }

    private func applySuggestionState(_ state: NoteSuggestionState) {
        suggestionState = state
        draftStatusStack.arrangedSubviews.forEach {
            draftStatusStack.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        switch state {
        case .hidden:
            currentDraftText = ""
            draftTray.isHidden = true
            draftBottomConstraint?.isActive = false
            draftTrayHeightConstraint?.constant = 0

        case .loading(let providerLabel):
            currentDraftText = ""
            draftTray.isHidden = false
            let row = NSStackView()
            row.orientation = .horizontal
            row.spacing = 6
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .mini
            spinner.startAnimation(nil)
            let label = NSTextField(labelWithString: "Drafting with \(providerLabel)…")
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
            let cancel = makeInlineButton("Cancel", action: #selector(cancelDraft(_:)), tint: .secondaryLabelColor)
            row.addArrangedSubview(spinner)
            row.addArrangedSubview(label)
            row.addArrangedSubview(NSView())
            row.addArrangedSubview(cancel)
            draftStatusStack.addArrangedSubview(row)
            draftTrayHeightConstraint?.constant = 36

        case .ready(let draft, let providerLabel):
            currentDraftText = draft
            draftTray.isHidden = false
            let preview = NSTextField(wrappingLabelWithString: draft)
            preview.font = NSFont(descriptor: NSFont.systemFont(ofSize: 12.5).fontDescriptor.withDesign(.serif) ?? NSFont.systemFont(ofSize: 12.5).fontDescriptor, size: 12.5)
            preview.textColor = .labelColor
            preview.maximumNumberOfLines = 4
            preview.lineBreakMode = .byTruncatingTail
            draftStatusStack.addArrangedSubview(preview)

            let actions = NSStackView()
            actions.orientation = .horizontal
            actions.spacing = 10
            let hasTyped = !textView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if hasTyped {
                actions.addArrangedSubview(makeInlineButton("Append", action: #selector(appendDraft(_:)), tint: .controlAccentColor, semibold: true))
                actions.addArrangedSubview(makeInlineButton("Replace", action: #selector(replaceWithDraft(_:)), tint: .secondaryLabelColor))
            } else {
                actions.addArrangedSubview(makeInlineButton("Insert", action: #selector(insertDraft(_:)), tint: .controlAccentColor, semibold: true))
            }
            actions.addArrangedSubview(makeInlineButton("Regenerate", action: #selector(triggerDraft(_:)), tint: .secondaryLabelColor))
            actions.addArrangedSubview(makeInlineButton("Dismiss", action: #selector(dismissDraft(_:)), tint: .secondaryLabelColor))
            actions.addArrangedSubview(NSView())
            let prov = NSTextField(labelWithString: providerLabel)
            prov.font = .systemFont(ofSize: 10.5)
            prov.textColor = .secondaryLabelColor
            actions.addArrangedSubview(prov)
            draftStatusStack.addArrangedSubview(actions)
            draftTrayHeightConstraint?.constant = 92

        case .failed(let diagnostic):
            currentDraftText = ""
            draftTray.isHidden = false
            let err = NSTextField(wrappingLabelWithString: diagnostic.headline)
            err.font = .systemFont(ofSize: 11, weight: .medium)
            err.textColor = AITheme.nsStatusError()
            err.maximumNumberOfLines = 2
            draftStatusStack.addArrangedSubview(err)

            let actions = NSStackView()
            actions.orientation = .horizontal
            actions.spacing = 10
            actions.addArrangedSubview(makeInlineButton("Retry", action: #selector(triggerDraft(_:)), tint: .controlAccentColor, semibold: true))
            actions.addArrangedSubview(makeInlineButton("Dismiss", action: #selector(dismissDraft(_:)), tint: .secondaryLabelColor))
            draftStatusStack.addArrangedSubview(actions)
            draftTrayHeightConstraint?.constant = 56
        }
        draftBottomConstraint?.isActive = !draftTray.isHidden
        edit.isEnabled = draftTray.isHidden
        preferredHeight = Self.baseHeight + extraHeight
        reposition()
    }

    private func makeInlineButton(_ title: String, action: Selector, tint: NSColor, semibold: Bool = false) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.isBordered = false
        button.font = .systemFont(ofSize: 11, weight: semibold ? .semibold : .regular)
        button.contentTintColor = tint
        return button
    }
}

private final class NoteEditButton: NSButton {
    override func accessibilityPerformPress() -> Bool {
        isEnabled && sendAction(action, to: target)
    }
}

private final class PlaceholderTextView: NSTextView {
    var placeholder = ""
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .foregroundColor: textColor ?? NSColor.labelColor,
            .font: font ?? NSFont.systemFont(ofSize: 13),
        ]
        // The view is flipped, so the text container origin is the top-left caret position.
        let padding = textContainer?.lineFragmentPadding ?? 5
        placeholder.draw(at: NSPoint(x: textContainerOrigin.x + padding, y: textContainerOrigin.y), withAttributes: attributes)
    }
}
