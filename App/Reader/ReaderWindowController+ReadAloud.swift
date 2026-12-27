import AppKit
import ReaderCore

/// Read Aloud for the window: one player, bound to the pane that asked for it.
extension ReaderWindowController {
    var isTTSPresented: Bool { tts.state.isPresented }

    func configureReadAloud() {
        readingPanes.forEach(watchReadAloudContent)
        pointReadAloudAtActivePane()
        tts.onToast = { [weak self] text in self?.session?.showToast(text) }
        tts.onStateChange = { [weak self] state in self?.renderReadAloud(state) }
        let player = ttsPlayer.view
        player.fallbackTitle = session?.bookURL.deletingPathExtension().lastPathComponent ?? ""
        player.onClose = { [weak self] in self?.tts.stop() }
        player.onPlayPause = { [weak self] in self?.tts.togglePlayPause() }
        player.onSkip = { [weak self] seconds in self?.tts.skip(bySeconds: seconds) }
        player.onStepSentence = { [weak self] delta in self?.tts.stepSentence(delta: delta) }
        player.onSeek = { [weak self] fraction, chapter in self?.tts.seek(toFraction: fraction, chapterIndex: chapter) }
        player.onExplain = { [weak self] in self?.explainSpokenSentence() }
        player.onSelectMode = { [weak self] mode in self?.tts.setMode(mode) }
        player.onSelectSpeed = { [weak self] rate in self?.tts.setRateMultiplier(rate) }
        player.onSelectPacerWPM = { [weak self] wpm in self?.tts.setPacerWPM(wpm) }
        player.onSelectVoice = { [weak self] voice in self?.tts.setVoiceIdentifier(voice) }
        player.onSetFollow = { [weak self] follow in self?.tts.setAutoScroll(follow) }
        player.onSetSpotlight = { [weak self] enabled in self?.tts.setSpotlight(enabled) }
        player.onSetRampEnabled = { [weak self] enabled in self?.tts.setRampEnabled(enabled) }
        player.onSelectRampTargetRate = { [weak self] target in self?.tts.setRampTargetRate(target) }
        player.onSelectRampTargetWPM = { [weak self] target in self?.tts.setRampTargetWPM(target) }
        appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { self?.updateTTSTheme() }
        }
    }

    /// Every pane added to the window reports when the text being read changes underneath it.
    func watchReadAloudContent(of pane: ReadingPane) {
        pane.web?.onTTSContentInvalidated = { [weak self, weak web = pane.web] in
            guard let self, self.tts.isActive, let web, self.tts.bridge === web else { return }
            self.tts.stop()
            self.session?.showToast("Read Aloud stopped — the document changed")
        }
    }

    /// Read Aloud follows the active pane. A pane that is playing keeps the voice until it stops.
    func pointReadAloudAtActivePane() {
        guard !tts.isActive, let session else { return }
        tts.bridge = activePaneController
        tts.documentPath = session.bookURL.path
        ttsPlayer.view.fallbackTitle = session.bookURL.deletingPathExtension().lastPathComponent
    }

    private func renderReadAloud(_ state: TTSEngineState) {
        // A closing pill keeps its last contents while it fades out.
        if state.isPresented { ttsPlayer.view.render(state) }
        guard state.isPresented != ttsPlayer.isVisible else { return }
        if state.isPresented { updateTTSTheme() }
        paneHost.showFolio(!state.isPresented && session?.sidebar != .contactSheet)
        ttsPlayer.setVisible(state.isPresented)
        toastBottom?.animator().constant = state.isPresented ? -TTSEngine.bottomInset : -32
        updateReadAloudToolbarItem()
    }

    func updateTTSTheme() {
        // The pill matches the book being read, which need not be in the active pane.
        guard let book = readingPanes.first(where: { $0.controller === tts.bridge })?.session ?? session else { return }
        let theme = book.isPDF ? nil : book.package.state.epubTheme
        let resolved: TTSPlayerTheme
        switch theme {
        case "night": resolved = .dark
        case "paper": resolved = .paper
        case "quiet": resolved = .light
        default:
            let systemDark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            resolved = tts.bridge?.preferredTTSAppearanceIsDark ?? systemDark ? .dark : .light
        }
        ttsPlayer.view.apply(theme: resolved)
    }

    func readAloudImage() -> NSImage? {
        let symbol = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Listen")
        guard isTTSPresented else { return symbol }
        return symbol?.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [.controlAccentColor]))
    }

    private func updateReadAloudToolbarItem() {
        window?.toolbar?.items.first { $0.itemIdentifier == .listen }?.image = readAloudImage()
    }

    /// The selection that exists right now; `session.selection` can outlive it.
    private func withActiveSelection(_ body: @escaping (SelectionContext?) -> Void) {
        let capture = { [weak self] (active: Bool) in
            guard let self, let session = self.session else { return }
            guard active else { return body(nil) }
            session.withSelection { [weak self] in body(self?.session?.selection) }
        }
        if let web = webController {
            web.hasActiveSelection(completion: capture)
        } else {
            capture(pdfController?.hasActiveSelection ?? false)
        }
    }

    // MARK: Starting

    /// Starts or jumps to `anchor` in `pane`. Another pane's playback stops first, so the
    /// anchor is never searched for in the wrong pane's book.
    func startReading(_ anchor: TTSStartAnchor, in pane: any ReadingPaneContent, key: TTSStartKey?, mode: TTSReadingMode = .audio) {
        closeHelp()
        if tts.isActive, tts.bridge !== pane { tts.stop() }
        if !tts.isActive {
            tts.bridge = pane
            if let book = readingPanes.first(where: { $0.controller === pane })?.session {
                tts.documentPath = book.bookURL.path
                tts.emphasizedTerms = ReadingPacerTiming.emphasizedTerms(from: book.concepts.flatMap { [$0.title] + $0.findTerms })
                ttsPlayer.view.fallbackTitle = book.bookURL.deletingPathExtension().lastPathComponent
            }
        }
        ttsStartKey = key
        tts.open(from: anchor, mode: mode)
    }

    /// Reads from `selection`, which was made in `pane`: by position, with its words as the fallback.
    func startReading(from selection: SelectionContext, in pane: any ReadingPaneContent, mode: TTSReadingMode = .audio) {
        guard let book = readingPanes.first(where: { $0.controller === pane })?.session ?? session else { return }
        // Locator indices are 0-based.
        let page = book.isPDF ? selection.page : (selection.page ?? book.page)
        let quote = TTSQuoteAnchor(
            text: selection.text, prefix: selection.prefix, suffix: selection.suffix,
            pageOrSection: selection.ttsStart?.pageOrSection ?? page.map { $0 - 1 }
        )
        let anchor: TTSStartAnchor = selection.ttsStart.map {
            .position(pageOrSection: $0.pageOrSection, utf16Offset: $0.utf16Offset, fallback: quote)
        } ?? .quote(quote)
        startReading(anchor, in: pane, key: startKey(for: selection, in: pane), mode: mode)
    }

    /// Reads from the selection in the active pane, or from what is on screen without one.
    func startReading(from selection: SelectionContext?, mode: TTSReadingMode = .audio) {
        guard let pane = activePaneController else { return }
        guard let selection else { return startReading(.viewport, in: pane, key: nil, mode: mode) }
        startReading(from: selection, in: pane, mode: mode)
    }

    private func startKey(for selection: SelectionContext, in pane: any ReadingPaneContent) -> TTSStartKey {
        TTSStartKey(pane: ObjectIdentifier(pane), position: selection.ttsStart, text: selection.text)
    }

    @objc func toggleReadAloud(_ sender: Any?) {
        withActiveSelection { [weak self] selection in
            guard let self else { return }
            let selected = selection.flatMap { selection in
                self.activePaneController.map { self.startKey(for: selection, in: $0) }
            }
            if self.tts.state.mode == .audio,
               TTSStartKey.toggleStops(isActive: self.tts.isActive, selected: selected, started: self.ttsStartKey) {
                self.tts.stop()
            } else {
                self.startReading(from: selection, mode: .audio)
            }
        }
    }

    /// Listening stops, the sentence it was on stays selected, and help opens for it.
    func explainSpokenSentence() {
        guard let sentence = tts.spokenSentence, let pane = tts.bridge as? any ReadingPaneContent else { return }
        tts.stop()
        if let index = readingPanes.firstIndex(where: { $0.controller === pane }), index != paneHost.activeIndex {
            paneHost.focus(at: index)
            activateCurrentPane()
        }
        pane.selectText(at: sentence) { [weak self, weak pane] found in
            guard let self, let pane, pane.view.window != nil else { return }
            guard found, let selection = pane.session.selection else {
                pane.session.showToast("That sentence could not be found on the page")
                return
            }
            let model = PassageHelpModel(selection: selection, session: pane.session)
            self.helpCard.open(model, in: pane, window: self)
            model.start()
        }
    }

    @objc func toggleSilentPacer(_ sender: Any?) {
        withActiveSelection { [weak self] selection in
            guard let self else { return }
            let selected = selection.flatMap { selection in
                self.activePaneController.map { self.startKey(for: selection, in: $0) }
            }
            if self.tts.state.mode == .pacer,
               TTSStartKey.toggleStops(isActive: self.tts.isActive, selected: selected, started: self.ttsStartKey) {
                self.tts.stop()
            } else {
                self.startReading(from: selection, mode: .pacer)
            }
        }
    }

    @objc func toggleFocusSpotlight(_ sender: Any?) {
        if tts.isActive {
            tts.setSpotlight(!tts.state.spotlightEnabled)
        } else {
            withActiveSelection { [weak self] selection in
                self?.startReading(from: selection, mode: .pacer)
            }
        }
    }

    @objc func readAloudFromSelection(_ sender: Any?) {
        withActiveSelection { [weak self] selection in
            guard let self else { return }
            guard let selection else {
                self.session?.showToast("Select some text to read from")
                return
            }
            self.startReading(from: selection)
        }
    }

    @objc func togglePreferAudiobook(_ sender: Any?) {
        let current = AppEnvironment.current.settings.load().ttsPreferAudiobook
        tts.setPreferAudiobook(!current)
    }
}
