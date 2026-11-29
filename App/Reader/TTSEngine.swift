import AVFoundation
import Foundation
import ReaderCore

extension Notification.Name {
    /// The player or Settings changed the saved speed or voice.
    static let ttsSettingsDidChange = Notification.Name("reader.ttsSettingsDidChange")
    /// An engine is about to speak; every other one stops, so only one voice is heard.
    static let readerTTSWillStart = Notification.Name("reader.ttsWillStart")
}

/// Everything the player shows.
struct TTSEngineState: Equatable {
    var isPresented = false
    var status = TTSPlaybackState.idle
    var chapterIndex = 0
    var chapterTitle = ""
    /// Transient loading status shown while Kokoro downloads or warms up.
    var statusDetail: String?
    /// Position in the current chapter, in 1.0x seconds, so it does not jump with speed.
    var elapsed: TimeInterval = 0
    var duration: TimeInterval = 0
    var rate = 1.0
    var voiceIdentifier: String?
    var autoScrollEnabled = true

    var progress: Double { duration > 0 ? min(max(elapsed / duration, 0), 1) : 0 }
}

/// Drives on-device Kokoro-82M synthesis (`KokoroEngineService`) and `AVAudioEngine`
/// playback through a document's chapter plans with gapless lookahead prefetching
/// and latency-compensated, sample-accurate word highlighting.
@MainActor
final class TTSEngine {
    static let bottomInset: CGFloat = 136

    weak var bridge: TTSDocumentBridge?
    var documentPath: String?
    var onStateChange: ((TTSEngineState) -> Void)?
    var onToast: ((String) -> Void)?

    private(set) var state = TTSEngineState()
    private(set) var generation: UInt64 = 0
    private(set) var chapters: [TTSChapterPlan] = []
    private(set) var chapterIndex = 0
    private(set) var segmentIndex = 0
    /// Start of the spoken word within the current segment.
    private(set) var utf16Offset = 0
    private(set) var reachedEnd = false
    private(set) var isLoading = false
    /// True while the player is open or still preparing to open.
    var isActive: Bool { state.isPresented || isLoading }

    private struct PageKey: Hashable, Sendable {
        let page: TTSSynthesisPage.ID
        let voiceID: String
        let rateHundredths: Int
    }

    private struct PrefetchTarget: Sendable {
        let page: TTSSynthesisPage
        let key: PageKey
    }

    private let loadSettings: () -> AISettings
    private let saveSettings: (AISettings) -> Void
    private let volume: Float
    private let service: KokoroEngineService

    private let audioEngine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private var audioGraphAttached = false
    private var configuredSampleRate: Int?
    private var configChangeObserver: NSObjectProtocol?
    private var statusObserver: NSObjectProtocol?
    private var settingsObserver: NSObjectProtocol?
    private var willStartObserver: NSObjectProtocol?

    private var playbackToken: UInt64 = 0
    private var prefetchGeneration: UInt64 = 0
    private var activeSynthesisTask: Task<Void, Never>?
    private var prefetchDriverTask: Task<Void, Never>?
    private var activePrefetchKey: PageKey?
    private var activePrefetchTask: Task<KokoroSynthesizedClip, Error>?
    private var prefetchCache: [PageKey: KokoroSynthesizedClip] = [:]
    private var prefetchOrder: [PageKey] = []
    private static let prefetchCacheLimit = 3

    /// The page being synthesized or played.
    private var currentPage: TTSSynthesisPage?
    private var currentClip: KokoroSynthesizedClip?
    /// Word clock of `currentClip`.
    private var timeline: TTSPageTimeline?
    /// Index into `timeline.words`.
    private var activeTimingIndex: Int?
    private var wordRange: NSRange?
    private var hasScheduledBuffer = false
    private var isBufferPaused = false
    private var finishedWhilePaused = false
    private var needsSynthesisOnResume = false
    private var hasEmittedFirstAudio = false
    private var systemVoiceTTS: SystemVoiceTTS?
    /// Set while the document is still locating the visible text to start from.
    /// Pause, speed, and voice changes keep it; anything that cancels speech drops it.
    private var pendingViewportStart: UInt64?
    private var syncTimer: Timer?
    /// Segments, by chapter, from a multi-segment page that failed. Each is synthesized
    /// alone, so that only the unreadable one is skipped.
    private var isolatedSegments: [Int: Set<Int>] = [:]
    private var frameBudget = KokoroFrameBudget()
    /// Segments skipped in a row because synthesis failed; playback pauses at the limit.
    private var consecutiveSynthesisFailures = 0
    private static let synthesisFailureLimit = 3

    init(
        loadSettings: @escaping () -> AISettings = { AppEnvironment.current.settings.load() },
        saveSettings: @escaping (AISettings) -> Void = { AppEnvironment.current.settings.save($0) },
        volume: Float = 1,
        service: KokoroEngineService = .shared
    ) {
        self.loadSettings = loadSettings
        self.saveSettings = saveSettings
        self.volume = volume
        self.service = service

        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: audioEngine,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleAudioConfigurationChange()
            }
        }

        statusObserver = NotificationCenter.default.addObserver(
            forName: .kokoroStatusDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.syncStatusDetailIfPreparing()
            }
        }

        settingsObserver = NotificationCenter.default.addObserver(
            forName: .ttsSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self, (notification.object as AnyObject?) !== self else { return }
                self.applyExternalSettingsChange()
            }
        }

        willStartObserver = NotificationCenter.default.addObserver(
            forName: .readerTTSWillStart,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self, (notification.object as AnyObject?) !== self, self.isActive else { return }
                self.stop()
            }
        }
    }

    deinit {
        syncTimer?.invalidate()
        activeSynthesisTask?.cancel()
        prefetchDriverTask?.cancel()
        activePrefetchTask?.cancel()
        if let configChangeObserver { NotificationCenter.default.removeObserver(configChangeObserver) }
        if let statusObserver { NotificationCenter.default.removeObserver(statusObserver) }
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        if let willStartObserver { NotificationCenter.default.removeObserver(willStartObserver) }
        playerNode.stop()
        audioEngine.stop()
    }

    // MARK: - Session

    /// Opens the player at `anchor`, or jumps there if it is already open.
    func open(from anchor: TTSStartAnchor) {
        if state.isPresented {
            announceStart()
            start(from: anchor, refreshViewport: true)
            return
        }
        guard let bridge else {
            onToast?("Read Aloud isn't available for this document yet")
            return
        }
        announceStart()
        // Start warming the cached Core ML model in parallel while chapters are extracted.
        if AppEnvironment.current.tts != .systemOnly {
            let preferredVoice = loadSettings().ttsVoiceIdentifier
            let svc = service
            Task { await svc.prewarmIfCached(preferredVoiceID: preferredVoice) }
        }
        hasEmittedFirstAudio = false
        AppMetrics.shared.begin(.ttsFirstAudio, key: documentPath ?? "tts", document: documentPath)

        generation &+= 1
        let request = generation
        isLoading = true
        bridge.buildTTSChapters { [weak self] plans in
            guard let self, self.isLoading, self.generation == request else { return }
            self.isLoading = false
            self.present(plans, from: anchor)
        }
    }

    private func announceStart() {
        NotificationCenter.default.post(name: .readerTTSWillStart, object: self)
    }

    private func present(_ plans: [TTSChapterPlan], from anchor: TTSStartAnchor) {
        guard plans.contains(where: { !$0.segments.isEmpty }) else {
            onToast?(bridge?.isTTSDocumentLoading == true
                ? "Document is still loading"
                : "No readable text in this document")
            publish()
            return
        }
        let settings = loadSettings()
        chapters = plans
        isolatedSegments = [:]
        clearPrefetchCache()
        let resolvedVoice = KokoroVoiceCatalog.resolve(settings.ttsVoiceIdentifier).id
        state = TTSEngineState(
            isPresented: true,
            rate: TTSRateMapper.clampedMultiplier(settings.ttsRateMultiplier),
            voiceIdentifier: resolvedVoice
        )
        bridge?.onManualScrollDuringTTS = { [weak self] in self?.userDidManuallyScroll() }
        bridge?.setTTSBottomInset(Self.bottomInset)
        start(from: anchor)
    }

    private func start(from anchor: TTSStartAnchor, refreshViewport: Bool = false) {
        if let resolution = TTSStartResolver.resolve(anchor, in: chapters) {
            if resolution.isApproximate { onToast?("Couldn't find that exact spot · Reading from the closest match") }
            let target = resolution.target
            speakFrom(chapterIndex: target.chapterIndex, segmentIndex: target.segmentIndex, utf16Offset: target.charOffset)
            return
        }
        if anchor != .viewport { onToast?("Couldn't find that text · Reading from the visible page") }
        guard refreshViewport, let bridge else {
            let top = bridge?.currentTTSViewportStart(in: chapters)
            speakFrom(chapterIndex: top?.chapterIndex ?? 0, segmentIndex: top?.segmentIndex ?? 0, utf16Offset: top?.utf16Offset ?? 0)
            return
        }
        cancelSpeech(cancelPrefetch: true)
        stopSyncTimer()
        needsSynthesisOnResume = true
        let request = generation
        pendingViewportStart = request
        state.status = .playing
        publish()
        bridge.resolveCurrentTTSViewportStart(in: chapters) { [weak self] top in
            guard let self, self.pendingViewportStart == request, self.state.isPresented else { return }
            self.move(
                chapter: top.chapterIndex, segment: top.segmentIndex, offset: top.utf16Offset,
                play: self.state.status == .playing, preservePrefetch: false, cause: .jump
            )
        }
    }

    /// Closes the player and silences speech.
    func stop() {
        cancelSpeech(cancelPrefetch: true)
        stopSyncTimer()
        clearPrefetchCache()
        isolatedSegments = [:]
        if audioEngine.isRunning { audioEngine.stop() }
        hasEmittedFirstAudio = false
        AppMetrics.shared.cancel(.ttsFirstAudio, key: documentPath ?? "tts")
        isLoading = false
        let svc = service
        Task { await svc.scheduleIdleUnload() }
        guard state.isPresented else { return }
        bridge?.clearTTSHighlight()
        bridge?.setTTSBottomInset(0)
        bridge?.onManualScrollDuringTTS = nil
        chapters = []
        wordRange = nil
        reachedEnd = false
        finishedWhilePaused = false
        needsSynthesisOnResume = false
        consecutiveSynthesisFailures = 0
        state = TTSEngineState(rate: state.rate, voiceIdentifier: state.voiceIdentifier)
        publish()
    }

    // MARK: - Transport

    func speakFrom(chapterIndex: Int, segmentIndex: Int, utf16Offset: Int, cause: TTSRepaintCause = .jump) {
        move(chapter: chapterIndex, segment: segmentIndex, offset: utf16Offset, play: true, preservePrefetch: false, cause: cause)
    }

    func togglePlayPause() {
        if state.status == .playing { pause() } else { resume() }
    }

    func pause() {
        guard state.isPresented, state.status == .playing else { return }
        if pendingViewportStart != nil {
            state.status = .paused
            publish()
            return
        }
        refreshFromPlaybackClock(forceHighlight: false, cause: nil)
        state.status = .paused
        state.statusDetail = nil
        stopSyncTimer()
        if AppEnvironment.current.tts == .systemOnly {
            systemVoiceTTS?.pause()
            publish()
            return
        }
        if hasScheduledBuffer {
            playerNode.pause()
            isBufferPaused = true
        } else {
            cancelSpeech(cancelPrefetch: true)
            needsSynthesisOnResume = true
        }
        publish()
    }

    func resume() {
        guard state.isPresented, state.status == .paused else { return }
        announceStart()
        // A passage selected while paused would look like a second spoken highlight.
        bridge?.clearTTSSelection()
        if pendingViewportStart != nil {
            state.status = .playing
            publish()
            return
        }
        if reachedEnd {
            speakFrom(chapterIndex: chapterIndex, segmentIndex: 0, utf16Offset: 0)
            return
        }
        if finishedWhilePaused {
            finishedWhilePaused = false
            advanceAfterCurrentPage()
            return
        }
        if AppEnvironment.current.tts == .systemOnly, systemVoiceTTS?.resume() == true {
            state.status = .playing
            publish()
            return
        }
        if hasScheduledBuffer, isBufferPaused, !needsSynthesisOnResume, currentClip != nil {
            do {
                if !audioEngine.isRunning { try audioEngine.start() }
                playerNode.play()
                isBufferPaused = false
                state.status = .playing
                startSyncTimer()
                publish()
                if let currentPage { schedulePrefetch(after: currentPage) }
                return
            } catch {
                needsSynthesisOnResume = true
            }
        }
        speakFrom(chapterIndex: chapterIndex, segmentIndex: segmentIndex, utf16Offset: utf16Offset, cause: .advance)
    }

    /// Skips wall-clock seconds at the current speed.
    func skip(bySeconds delta: TimeInterval) {
        guard state.isPresented, let target = TTSTimeEstimator.skip(
            bySeconds: delta, chapterIndex: chapterIndex, segmentIndex: segmentIndex,
            charOffset: utf16Offset, rate: state.rate, in: chapters
        ) else { return }
        if delta > 0, target.reachedEnd, target.chapterIndex == chapters.count - 1 {
            finishAtEnd()
            return
        }
        move(to: target)
    }

    /// Scrubber position `0...1` within the chapter the drag began in.
    func seek(toFraction fraction: Double, chapterIndex chapter: Int) {
        guard state.isPresented,
              let target = TTSTimeEstimator.seek(toFraction: fraction, chapterIndex: chapter, in: chapters) else { return }
        move(to: target)
    }

    private func move(to target: TTSSeekTarget) {
        move(
            chapter: target.chapterIndex,
            segment: target.segmentIndex,
            offset: target.charOffset,
            play: state.status == .playing,
            preservePrefetch: false,
            cause: .jump
        )
    }

    // MARK: - Settings

    func setRateMultiplier(_ multiplier: Double) {
        let rate = TTSRateMapper.clampedMultiplier(multiplier)
        guard rate != state.rate else { return }
        refreshFromPlaybackClock(forceHighlight: false)
        state.rate = rate
        clearPrefetchCache()
        persist { $0.ttsRateMultiplier = rate }
        restartAtCurrentWord()
    }

    func setVoiceIdentifier(_ identifier: String?) {
        let resolved = KokoroVoiceCatalog.resolve(identifier).id
        guard resolved != state.voiceIdentifier else { return }
        state.voiceIdentifier = resolved
        frameBudget = KokoroFrameBudget()
        clearPrefetchCache()
        persist { $0.ttsVoiceIdentifier = resolved }
        restartAtCurrentWord()
    }

    private func applyExternalSettingsChange() {
        let saved = loadSettings()
        let rate = TTSRateMapper.clampedMultiplier(saved.ttsRateMultiplier)
        let voice = KokoroVoiceCatalog.resolve(saved.ttsVoiceIdentifier).id
        var changed = false
        if abs(rate - state.rate) > 0.0001 {
            refreshFromPlaybackClock(forceHighlight: false)
            state.rate = rate
            changed = true
        }
        if voice != state.voiceIdentifier {
            state.voiceIdentifier = voice
            frameBudget = KokoroFrameBudget()
            changed = true
        }
        guard changed else { return }
        clearPrefetchCache()
        restartAtCurrentWord()
    }

    private func persist(_ change: (inout AISettings) -> Void) {
        var settings = loadSettings()
        change(&settings)
        saveSettings(settings)
        NotificationCenter.default.post(name: .ttsSettingsDidChange, object: self)
    }

    private func restartAtCurrentWord() {
        // A pending start picks up the new speed or voice when it lands.
        guard state.isPresented, !reachedEnd, pendingViewportStart == nil else {
            publish()
            return
        }
        move(
            chapter: chapterIndex,
            segment: segmentIndex,
            offset: utf16Offset,
            play: state.status == .playing,
            preservePrefetch: false,
            cause: .repaint
        )
    }

    // MARK: - Follow text

    func setAutoScroll(_ enabled: Bool) {
        guard state.isPresented else { return }
        state.autoScrollEnabled = enabled
        if enabled { bridge?.scrollToActiveTTSHighlight(animated: true) }
        publish()
    }

    func userDidManuallyScroll() {
        guard state.isPresented, state.autoScrollEnabled else { return }
        state.autoScrollEnabled = false
        onToast?("Follow-text paused · Click ≡ to re-center")
        publish()
    }

    // MARK: - Queue & Synthesis

    private var activeVoiceID: String {
        KokoroVoiceCatalog.resolve(state.voiceIdentifier).id
    }

    private func pageKey(for page: TTSSynthesisPage) -> PageKey {
        PageKey(
            page: page.id,
            voiceID: activeVoiceID,
            rateHundredths: Int((state.rate * 100).rounded())
        )
    }

    private func plannedPage(chapter: Int, segment: Int, offset: Int, budget: TTSPageBudget) -> TTSSynthesisPage? {
        TTSSynthesisPager.page(
            in: chapters[chapter], segmentIndex: segment, offset: offset,
            budget: budget, isolated: isolatedSegments[chapter] ?? []
        )
    }

    /// The first page after a start or seek, sized for the current speed.
    private var openingBudget: TTSPageBudget {
        .opening(maxBaseSeconds: frameBudget.maxBaseSeconds(
            forFrames: frameBudget.openingMaxFrames,
            speed: KokoroSpeedPlan(rate: state.rate).kokoroSpeed
        ))
    }

    /// True when a failed page should be retried one segment at a time.
    private static func shouldIsolate(_ page: TTSSynthesisPage, after error: Error) -> Bool {
        guard page.spans.count > 1, let error = error as? KokoroServiceError else { return false }
        switch error {
        case .unpronounceableText, .synthesisFailed: return true
        case .modelUnavailable: return false
        }
    }

    private func isolate(_ page: TTSSynthesisPage) {
        isolatedSegments[page.chapterIndex, default: []].formUnion(page.spans.map(\.segmentIndex))
    }

    private func cancelPrefetchTasks() {
        prefetchGeneration &+= 1
        prefetchDriverTask?.cancel()
        prefetchDriverTask = nil
        activePrefetchTask?.cancel()
        activePrefetchTask = nil
        activePrefetchKey = nil
    }

    private func cancelSpeech(cancelPrefetch: Bool) {
        generation &+= 1
        playbackToken &+= 1
        activeSynthesisTask?.cancel()
        activeSynthesisTask = nil
        if cancelPrefetch {
            cancelPrefetchTasks()
        }
        systemVoiceTTS?.stop()
        playerNode.stop()
        currentPage = nil
        currentClip = nil
        timeline = nil
        activeTimingIndex = nil
        hasScheduledBuffer = false
        isBufferPaused = false
        finishedWhilePaused = false
        pendingViewportStart = nil
        state.statusDetail = nil
    }

    private func clearPrefetchCache() {
        cancelPrefetchTasks()
        prefetchCache.removeAll()
        prefetchOrder.removeAll()
    }

    private func storePrefetch(_ clip: KokoroSynthesizedClip, for key: PageKey) {
        if prefetchCache[key] == nil {
            prefetchOrder.append(key)
        }
        prefetchCache[key] = clip
        while prefetchOrder.count > Self.prefetchCacheLimit {
            let evicted = prefetchOrder.removeFirst()
            prefetchCache.removeValue(forKey: evicted)
        }
    }

    /// The first position at or after the request that still has something to say.
    private func speakablePosition(chapter: Int, segment: Int, offset: Int) -> (chapter: Int, segment: Int, offset: Int)? {
        var chapter = max(chapter, 0)
        var segment = max(segment, 0)
        var offset = max(offset, 0)
        while chapter < chapters.count {
            let segments = chapters[chapter].segments
            while segment < segments.count {
                let text = segments[segment].text as NSString
                if offset < text.length {
                    let start = text.rangeOfComposedCharacterSequence(at: offset).location
                    let remaining = text.substring(from: start)
                    if remaining.contains(where: { $0.isLetter || $0.isNumber }) {
                        return (chapter, segment, start)
                    }
                }
                segment += 1
                offset = 0
            }
            chapter += 1
            segment = 0
            offset = 0
        }
        return nil
    }

    /// `continuation` is true when this follows the previous page, which takes the steady
    /// budget the prefetch planned with. Anything else starts with a short opening page.
    private func move(
        chapter: Int, segment: Int, offset: Int, play: Bool, preservePrefetch: Bool,
        cause: TTSRepaintCause, continuation: Bool = false
    ) {
        guard state.isPresented else { return }
        cancelSpeech(cancelPrefetch: !preservePrefetch)
        guard let position = speakablePosition(chapter: chapter, segment: segment, offset: offset) else {
            finishAtEnd()
            return
        }
        chapterIndex = position.chapter
        segmentIndex = position.segment
        utf16Offset = position.offset
        reachedEnd = false
        let current = chapters[chapterIndex].segments[segmentIndex]
        wordRange = current.wordRanges.first { $0.location <= utf16Offset && utf16Offset < $0.end }?.nsRange
            ?? (utf16Offset == 0 ? current.wordRanges.first?.nsRange : nil)
        state.status = play ? .playing : .paused
        needsSynthesisOnResume = !play
        resetElapsed()
        // An explicit jump takes the view with it, and the selection that asked for it has done its job.
        if cause == .jump {
            state.autoScrollEnabled = true
            bridge?.clearTTSSelection()
        }
        highlight(cause)
        if play {
            beginSynthesizingCurrentPage(budget: continuation ? .steady : openingBudget)
        } else {
            stopSyncTimer()
        }
        publish()
    }

    private func beginSynthesizingCurrentPage(budget: TTSPageBudget) {
        let gen = generation
        // The system voice speaks one segment at a time. With no page or timeline,
        // finishing advances past this segment only.
        if AppEnvironment.current.tts == .systemOnly {
            currentPage = nil
            timeline = nil
            let sliceOffset = utf16Offset
            let segmentText = chapters[chapterIndex].segments[segmentIndex].text as NSString
            speakWithSystemVoice(
                sliceText: segmentText.substring(from: sliceOffset), sliceOffset: sliceOffset, generation: gen
            )
            return
        }
        guard let page = plannedPage(chapter: chapterIndex, segment: segmentIndex, offset: utf16Offset, budget: budget) else {
            advanceAfterCurrentPage()
            return
        }
        currentPage = page
        let key = pageKey(for: page)

        // 1. Instant hit from completed lookahead cache.
        if let cached = prefetchCache.removeValue(forKey: key) {
            prefetchOrder.removeAll { $0 == key }
            playClip(cached, page: page, generation: gen)
            return
        }

        // 2. Join already-running prefetch for this exact key instead of discarding partial work.
        let joinedTask: Task<KokoroSynthesizedClip, Error>?
        if activePrefetchKey == key, let inFlight = activePrefetchTask {
            joinedTask = inFlight
            activePrefetchKey = nil
            activePrefetchTask = nil
            // Stop the driver so it can't start another prefetch; leave `inFlight` running.
            prefetchGeneration &+= 1
            prefetchDriverTask?.cancel()
            prefetchDriverTask = nil
        } else {
            // Unrelated prefetch shouldn't delay the active segment.
            cancelPrefetchTasks()
            joinedTask = nil
        }

        let voiceID = activeVoiceID
        let rate = state.rate
        let svc = service

        activeSynthesisTask = Task { [weak self] in
            let initialStatus = await svc.currentStatus()
            if case .ready = initialStatus {
                // Already warm — avoid banner flicker.
            } else {
                await MainActor.run { [weak self] in
                    guard let self, self.generation == gen,
                          self.state.isPresented, self.state.status == .playing else { return }
                    self.state.statusDetail = Self.loadingBanner(for: initialStatus)
                    self.publish()
                }
            }

            do {
                let clip: KokoroSynthesizedClip
                if let joinedTask {
                    clip = try await withTaskCancellationHandler {
                        try await joinedTask.value
                    } onCancel: {
                        joinedTask.cancel()
                    }
                } else {
                    clip = try await svc.synthesize(
                        text: page.text,
                        voiceID: voiceID,
                        rate: rate,
                        allowShortClipPadding: page.spans.count == 1
                    )
                }
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.generation == gen,
                          self.state.isPresented, self.state.status == .playing else { return }
                    self.activeSynthesisTask = nil
                    self.playClip(clip, page: page, generation: gen)
                }
            } catch is CancellationError {
                return
            } catch let error as KokoroServiceError {
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.generation == gen,
                          self.state.isPresented, self.state.status == .playing else { return }
                    self.activeSynthesisTask = nil
                    if Self.shouldIsolate(page, after: error) {
                        // Plan the same spot again, now as single-segment pages.
                        self.isolate(page)
                        self.move(
                            chapter: page.chapterIndex, segment: page.id.firstSegmentIndex,
                            offset: page.id.startOffset, play: true, preservePrefetch: true,
                            cause: .advance, continuation: true
                        )
                        return
                    }
                    switch error {
                    case .unpronounceableText:
                        self.advanceAfterCurrentPage()
                    case .synthesisFailed(let detail):
                        self.skipFailedSegment(detail)
                    case .modelUnavailable(let detail):
                        self.handleSynthesisFailure("Kokoro TTS unavailable: \(detail)")
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.generation == gen,
                          self.state.isPresented, self.state.status == .playing else { return }
                    self.activeSynthesisTask = nil
                    self.handleSynthesisFailure("Read Aloud paused: \(error.localizedDescription)")
                }
            }
        }
    }

    private func skipFailedSegment(_ detail: String) {
        consecutiveSynthesisFailures += 1
        guard consecutiveSynthesisFailures < Self.synthesisFailureLimit else {
            // Start over so that pressing Play can retry, then skip past the bad stretch.
            consecutiveSynthesisFailures = 0
            handleSynthesisFailure("Read Aloud paused: \(detail)")
            return
        }
        onToast?("Skipped unreadable sentence")
        advanceAfterCurrentPage()
    }

    private func handleSynthesisFailure(_ message: String) {
        state.status = .paused
        state.statusDetail = nil
        needsSynthesisOnResume = true
        stopSyncTimer()
        onToast?(message)
        publish()
    }

    private static func loadingBanner(for status: KokoroModelStatus) -> String {
        switch status {
        case .preparing(let text): return text
        case .notDownloaded: return "Downloading Kokoro voice model…"
        case .cached: return "Loading Kokoro voice…"
        case .ready: return ""
        case .failed: return "Retrying Kokoro voice…"
        }
    }

    private func syncStatusDetailIfPreparing() {
        guard state.isPresented, state.status == .playing, activeSynthesisTask != nil, !hasScheduledBuffer else { return }
        let gen = generation
        let svc = service
        Task { [weak self] in
            let current = await svc.currentStatus()
            await MainActor.run { [weak self] in
                guard let self, self.generation == gen, self.state.isPresented,
                      self.state.status == .playing, self.activeSynthesisTask != nil,
                      !self.hasScheduledBuffer else { return }
                if case .preparing(let message) = current {
                    self.state.statusDetail = message
                    self.publish()
                }
            }
        }
    }

    // MARK: - AVAudioEngine Playback

    private func ensureAudioGraph(sampleRate: Int) throws -> AVAudioFormat {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 1) else {
            throw KokoroServiceError.synthesisFailed("Invalid audio sample rate \(sampleRate)")
        }
        if !audioGraphAttached {
            audioEngine.attach(playerNode)
            audioEngine.attach(timePitch)
            audioGraphAttached = true
        }
        if configuredSampleRate != sampleRate {
            if audioEngine.isRunning { audioEngine.stop() }
            audioEngine.disconnectNodeOutput(playerNode)
            audioEngine.disconnectNodeOutput(timePitch)
            audioEngine.connect(playerNode, to: timePitch, format: format)
            audioEngine.connect(timePitch, to: audioEngine.mainMixerNode, format: format)
            configuredSampleRate = sampleRate
            audioEngine.prepare()
        }
        if !audioEngine.isRunning {
            try audioEngine.start()
        }
        return format
    }

    private func playClip(_ clip: KokoroSynthesizedClip, page: TTSSynthesisPage, generation gen: UInt64) {
        guard gen == generation, state.isPresented, state.status == .playing else { return }
        state.statusDetail = nil

        guard !clip.samples.isEmpty, clip.sampleRate > 0 else {
            advanceAfterCurrentPage()
            return
        }

        do {
            let format = try ensureAudioGraph(sampleRate: clip.sampleRate)
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(clip.samples.count)
            ) else {
                handleSynthesisFailure("Read Aloud paused: Could not allocate audio buffer")
                return
            }
            buffer.frameLength = AVAudioFrameCount(clip.samples.count)
            if let channel = buffer.floatChannelData?[0] {
                clip.samples.withUnsafeBufferPointer { source in
                    if let base = source.baseAddress {
                        channel.update(from: base, count: source.count)
                    }
                }
            }

            timePitch.pitch = 0
            timePitch.rate = clip.speedPlan.timePitchRate
            timePitch.bypass = !clip.speedPlan.needsTimePitch
            playerNode.volume = volume

            playbackToken &+= 1
            let token = playbackToken
            playerNode.stop()

            let clock = TTSPageTimeline(page: page, pageTimings: clip.timings, rawDuration: clip.rawAudioDuration)
            currentClip = clip
            timeline = clock
            activeTimingIndex = nil
            hasScheduledBuffer = true
            isBufferPaused = false
            finishedWhilePaused = false
            needsSynthesisOnResume = false

            if let firstWord = clock.words.first {
                activeTimingIndex = 0
                select(firstWord)
            } else {
                segmentIndex = page.spans[0].segmentIndex
                utf16Offset = page.spans[0].segmentStartOffset
            }
            highlight(.advance)

            playerNode.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { [weak self] _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self,
                              gen == self.generation,
                              token == self.playbackToken,
                              self.state.isPresented else { return }
                        if self.state.status == .playing {
                            self.advanceAfterCurrentPage()
                        } else if self.state.status == .paused {
                            self.hasScheduledBuffer = false
                            self.isBufferPaused = false
                            self.finishedWhilePaused = true
                        }
                    }
                }
            }
            playerNode.play()
            emitFirstAudioIfNeeded(engine: "kokoro")
            consecutiveSynthesisFailures = 0
            startSyncTimer()
            publish()
            // A padded clip's frames include the stretched pause.
            if !clip.wasPadded {
                frameBudget.observe(
                    baseSeconds: TTSTimeEstimator.baseDuration(for: page.text),
                    speed: clip.speedPlan.kokoroSpeed,
                    acousticFrames: clip.acousticFrames
                )
            }
            schedulePrefetch(after: page)
        } catch {
            handleSynthesisFailure("Read Aloud paused: \(error.localizedDescription)")
        }
    }

    /// Where the page after `page` is looked for.
    private func endPosition(of page: TTSSynthesisPage) -> (chapter: Int, segment: Int, offset: Int) {
        let last = chapters[page.chapterIndex].segments[page.lastSegmentIndex]
        return (page.chapterIndex, page.lastSegmentIndex, last.utf16Length)
    }

    private func advanceAfterCurrentPage() {
        // Read before `move`, which clears the current page.
        let end: (chapter: Int, segment: Int, offset: Int)
        if let currentPage {
            end = endPosition(of: currentPage)
        } else if chapters.indices.contains(chapterIndex),
                  chapters[chapterIndex].segments.indices.contains(segmentIndex) {
            end = (chapterIndex, segmentIndex, chapters[chapterIndex].segments[segmentIndex].utf16Length)
        } else {
            finishAtEnd()
            return
        }
        move(
            chapter: end.chapter, segment: end.segment, offset: end.offset,
            play: true, preservePrefetch: true, cause: .advance, continuation: true
        )
    }

    /// Synthesizes the two pages after `page` ahead of time.
    private func schedulePrefetch(after page: TTSSynthesisPage) {
        guard state.isPresented, state.status == .playing else { return }

        var targets: [PrefetchTarget] = []
        var previous = page
        for _ in 0..<2 {
            let end = endPosition(of: previous)
            guard let next = speakablePosition(chapter: end.chapter, segment: end.segment, offset: end.offset),
                  let planned = plannedPage(chapter: next.chapter, segment: next.segment, offset: next.offset, budget: .steady)
            else { break }
            targets.append(PrefetchTarget(page: planned, key: pageKey(for: planned)))
            previous = planned
        }

        // Keep any in-flight prefetch if it matches one of our desired lookahead pages.
        let preserved: (target: PrefetchTarget, task: Task<KokoroSynthesizedClip, Error>)?
        if let activeTask = activePrefetchTask, let target = targets.first(where: { $0.key == activePrefetchKey }) {
            preserved = (target, activeTask)
            prefetchDriverTask?.cancel()
            prefetchDriverTask = nil
        } else {
            preserved = nil
            cancelPrefetchTasks()
        }

        let pendingTargets = targets.filter { prefetchCache[$0.key] == nil }
        guard !pendingTargets.isEmpty else { return }

        prefetchGeneration &+= 1
        let prefetchGen = prefetchGeneration
        let voiceID = activeVoiceID
        let rate = state.rate
        let svc = service

        prefetchDriverTask = Task { [weak self] in
            // Finish any preserved in-flight prefetch first so its work is stored and never wasted.
            if let preserved {
                let result = await preserved.task.result
                guard !Task.isCancelled,
                      self?.completePrefetch(result, for: preserved.target, generation: prefetchGen) == true else { return }
            }

            for target in pendingTargets {
                guard !Task.isCancelled else { return }
                if target.key == preserved?.target.key { continue }

                let alreadyCached = await MainActor.run { [weak self] () -> Bool in
                    guard let self, self.prefetchGeneration == prefetchGen, self.state.isPresented else { return true }
                    return self.prefetchCache[target.key] != nil
                }
                if alreadyCached { continue }

                let synthTask = Task<KokoroSynthesizedClip, Error> {
                    try await svc.synthesize(
                        text: target.page.text,
                        voiceID: voiceID,
                        rate: rate,
                        allowShortClipPadding: target.page.spans.count == 1
                    )
                }

                let registered = await MainActor.run { [weak self] () -> Bool in
                    guard let self, self.prefetchGeneration == prefetchGen, self.state.isPresented else { return false }
                    self.activePrefetchKey = target.key
                    self.activePrefetchTask = synthTask
                    return true
                }
                guard registered else {
                    synthTask.cancel()
                    return
                }

                let result = await synthTask.result
                guard !Task.isCancelled,
                      self?.completePrefetch(result, for: target, generation: prefetchGen) == true else { return }
            }
        }
    }

    /// Files a finished lookahead page. False means the driver that awaited it must stop.
    private func completePrefetch(
        _ result: Result<KokoroSynthesizedClip, Error>, for target: PrefetchTarget, generation gen: UInt64
    ) -> Bool {
        guard prefetchGeneration == gen, state.isPresented else { return false }
        if activePrefetchKey == target.key {
            activePrefetchKey = nil
            activePrefetchTask = nil
        }
        switch result {
        case .success(let clip):
            storePrefetch(clip, for: target.key)
            return true
        case .failure(let error):
            guard Self.shouldIsolate(target.page, after: error) else { return true }
            isolate(target.page)
            // Later targets were planned around the failed page. Plan them again so the
            // single-segment pages are ready before the playing page ends. Without a
            // buffer, the page being synthesized schedules this itself.
            if hasScheduledBuffer, let currentPage { schedulePrefetch(after: currentPage) }
            return false
        }
    }

    private func handleAudioConfigurationChange() {
        configuredSampleRate = nil
        // If we are still downloading or synthesizing the first clip, let synthesis finish
        // and connect cleanly to the new output route when playClip runs.
        guard hasScheduledBuffer || currentClip != nil else { return }
        playbackToken &+= 1
        hasScheduledBuffer = false
        isBufferPaused = false
        needsSynthesisOnResume = true
        stopSyncTimer()
        guard state.isPresented, state.status == .playing else { return }
        move(chapter: chapterIndex, segment: segmentIndex, offset: utf16Offset, play: true, preservePrefetch: true, cause: .repaint)
    }

    // MARK: - Word Highlight & Elapsed Time Sync

    private func currentBufferPlaybackTime() -> TimeInterval? {
        guard hasScheduledBuffer,
              let nodeTime = playerNode.lastRenderTime,
              nodeTime.isSampleTimeValid,
              let playerTime = playerNode.playerTime(forNodeTime: nodeTime),
              playerTime.isSampleTimeValid,
              playerTime.sampleRate > 0 else { return nil }
        let rawSec = Double(playerTime.sampleTime) / playerTime.sampleRate
        let outputLatency = max(0, audioEngine.outputNode.presentationLatency)
        let pitchLatency = timePitch.bypass ? 0 : max(0, timePitch.latency)
        let rateScale = timePitch.bypass ? 1.0 : Double(timePitch.rate)
        return max(0, rawSec - (outputLatency + pitchLatency) * rateScale)
    }

    private func startSyncTimer() {
        guard syncTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshFromPlaybackClock(forceHighlight: false)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        syncTimer = timer
    }

    private func stopSyncTimer() {
        syncTimer?.invalidate()
        syncTimer = nil
    }

    /// A nil `cause` paints without ever scrolling, for the last refresh before a pause.
    private func refreshFromPlaybackClock(forceHighlight: Bool, cause: TTSRepaintCause? = .advance) {
        guard state.status == .playing,
              let timeline,
              chapters.indices.contains(chapterIndex),
              let playbackSec = currentBufferPlaybackTime() else { return }

        var shouldPublish = false
        if let idx = timeline.activeWordIndex(at: playbackSec),
           forceHighlight || idx != activeTimingIndex {
            activeTimingIndex = idx
            select(timeline.words[idx])
            highlight(cause)
            shouldPublish = true
        }

        let projected = timeline.baseElapsed(at: playbackSec, in: chapters[chapterIndex])
        if abs(projected - state.elapsed) >= 0.05 || shouldPublish {
            state.elapsed = max(state.elapsed, projected)
            shouldPublish = true
        }
        if shouldPublish { publish() }
    }

    private func select(_ word: TTSPageWordTiming) {
        segmentIndex = word.segmentIndex
        utf16Offset = word.utf16RangeInSegment.location
        wordRange = word.utf16RangeInSegment.nsRange
    }

    private func resetElapsed() {
        guard chapters.indices.contains(chapterIndex) else { return }
        state.elapsed = chapters[chapterIndex].baseTime(segmentIndex: segmentIndex, utf16Offset: utf16Offset)
    }

    /// Stops at the end of the last chapter and leaves the player open.
    private func finishAtEnd() {
        cancelSpeech(cancelPrefetch: true)
        stopSyncTimer()
        guard let last = chapters.lastIndex(where: { !$0.segments.isEmpty }) else { return }
        chapterIndex = last
        segmentIndex = chapters[last].segments.count - 1
        utf16Offset = chapters[last].segments[segmentIndex].utf16Length
        wordRange = nil
        reachedEnd = true
        needsSynthesisOnResume = true
        state.status = .paused
        resetElapsed()
        bridge?.clearTTSHighlight()
        publish()
    }

    private func highlight(_ cause: TTSRepaintCause?) {
        guard chapters.indices.contains(chapterIndex), chapters[chapterIndex].segments.indices.contains(segmentIndex) else { return }
        let chapter = chapters[chapterIndex]
        let intent = cause?.scrollIntent(isPlaying: state.status == .playing, followEnabled: state.autoScrollEnabled) ?? .none
        bridge?.applyTTSHighlight(
            chapter: chapter, segment: chapter.segments[segmentIndex],
            wordRangeInSegment: wordRange, intent: intent
        )
    }

    private func publish() {
        if state.isPresented, chapters.indices.contains(chapterIndex) {
            state.chapterIndex = chapterIndex
            state.chapterTitle = chapters[chapterIndex].title
            state.duration = chapters[chapterIndex].estimatedDurationSec
        }
        onStateChange?(state)
    }

    private func speakWithSystemVoice(sliceText: String, sliceOffset: Int, generation gen: UInt64) {
        let adapter = systemVoiceTTS ?? SystemVoiceTTS()
        systemVoiceTTS = adapter
        adapter.speak(
            text: sliceText,
            rateMultiplier: state.rate,
            volume: volume,
            onStart: { [weak self] in
                guard let self, self.generation == gen, self.state.isPresented else { return }
                self.emitFirstAudioIfNeeded(engine: "system")
            },
            onWordRange: { [weak self] range in
                guard let self, self.generation == gen, self.state.isPresented, self.state.status == .playing else { return }
                self.utf16Offset = sliceOffset + range.location
                self.wordRange = NSRange(location: sliceOffset + range.location, length: range.length)
                self.highlight(.advance)
                self.publish()
            },
            onFinish: { [weak self] in
                guard let self, self.generation == gen, self.state.isPresented, self.state.status == .playing else { return }
                self.advanceAfterCurrentPage()
            }
        )
    }

    private func emitFirstAudioIfNeeded(engine: String) {
        guard !hasEmittedFirstAudio else { return }
        hasEmittedFirstAudio = true
        ReaderSignals.emit(
            ReaderSignals.ttsFirstAudio,
            object: self,
            document: documentPath,
            info: [
                "engine": engine,
                "chapter": "\(chapterIndex)",
                "segment": "\(segmentIndex)",
            ]
        )
        AppMetrics.shared.end(.ttsFirstAudio, key: documentPath ?? "tts", extraInfo: ["engine": engine])
    }
}
