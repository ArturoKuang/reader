import Foundation
import ReaderCore

extension Notification.Name {
    /// The player or Settings changed the saved speed or voice.
    static let ttsSettingsDidChange = Notification.Name("reader.ttsSettingsDidChange")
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

/// Drives on-device Kokoro-82M synthesis (`KokoroEngineService`) and audio playback
/// through a document's chapter plans with gapless lookahead prefetching and
/// latency-compensated, sample-accurate word highlighting.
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

    private let loadSettings: () -> AISettings
    private let saveSettings: (AISettings) -> Void
    private let volume: Float
    private let service: KokoroEngineService
    private let audioPlayer: TTSAudioPlayer
    private let prefetcher = TTSPrefetchController()

    private var statusObserver: NSObjectProtocol?
    private var settingsObserver: NSObjectProtocol?
    private var activeSynthesisTask: Task<Void, Never>?

    private var currentClip: KokoroSynthesizedClip?
    private var currentSliceStartOffset = 0
    private var activeTimingIndex: Int?
    private var wordRange: NSRange?
    private var finishedWhilePaused = false
    private var needsSynthesisOnResume = false
    private var hasEmittedFirstAudio = false
    private var systemVoiceTTS: SystemVoiceTTS?
    private var syncTimer: Timer?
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
        self.audioPlayer = TTSAudioPlayer(volume: volume)

        audioPlayer.onConfigurationChange = { [weak self] in
            self?.handleAudioConfigurationChange()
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
    }

    deinit {
        syncTimer?.invalidate()
        activeSynthesisTask?.cancel()
        if let statusObserver { NotificationCenter.default.removeObserver(statusObserver) }
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
    }

    // MARK: - Session

    /// Opens the player at `anchor`, or jumps there if it is already open.
    func open(from anchor: TTSStartAnchor) {
        if state.isPresented {
            start(from: anchor, refreshViewport: true)
            return
        }
        guard let bridge else {
            onToast?("Read Aloud isn't available for this document yet")
            return
        }
        // Start warming the cached Core ML model in parallel while chapters are extracted.
        if AppEnvironment.current.tts != .systemOnly {
            let preferredVoice = loadSettings().ttsVoiceIdentifier
            let svc = service
            Task { await svc.prewarmIfCached(preferredVoiceID: preferredVoice) }
        }
        hasEmittedFirstAudio = false

        generation &+= 1
        let request = generation
        isLoading = true
        bridge.buildTTSChapters { [weak self] plans in
            guard let self, self.isLoading, self.generation == request else { return }
            self.isLoading = false
            self.present(plans, from: anchor)
        }
    }

    private func present(_ plans: [TTSChapterPlan], from anchor: TTSStartAnchor) {
        guard plans.contains(where: { !$0.segments.isEmpty }) else {
            onToast?("No readable text in this document")
            publish()
            return
        }
        let settings = loadSettings()
        chapters = plans
        prefetcher.clearAll()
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
        bridge.resolveCurrentTTSViewportStart(in: chapters) { [weak self] top in
            guard let self, self.generation == request, self.state.isPresented else { return }
            self.speakFrom(chapterIndex: top.chapterIndex, segmentIndex: top.segmentIndex, utf16Offset: top.utf16Offset)
        }
    }

    /// Closes the player and silences speech.
    func stop() {
        cancelSpeech(cancelPrefetch: true)
        stopSyncTimer()
        prefetcher.clearAll()
        audioPlayer.stopEngine()
        hasEmittedFirstAudio = false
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
        refreshFromPlaybackClock(forceHighlight: false, cause: nil)
        state.status = .paused
        state.statusDetail = nil
        stopSyncTimer()
        if AppEnvironment.current.tts == .systemOnly {
            systemVoiceTTS?.pause()
            publish()
            return
        }
        if audioPlayer.hasScheduledBuffer {
            audioPlayer.pause()
        } else {
            cancelSpeech(cancelPrefetch: true)
            needsSynthesisOnResume = true
        }
        publish()
    }

    func resume() {
        guard state.isPresented, state.status == .paused else { return }
        // A passage selected while paused would look like a second spoken highlight.
        bridge?.clearTTSSelection()
        if reachedEnd {
            speakFrom(chapterIndex: chapterIndex, segmentIndex: 0, utf16Offset: 0)
            return
        }
        if finishedWhilePaused {
            finishedWhilePaused = false
            advanceAfterCurrentSegment()
            return
        }
        if AppEnvironment.current.tts == .systemOnly, systemVoiceTTS?.resume() == true {
            state.status = .playing
            publish()
            return
        }
        if audioPlayer.hasScheduledBuffer, audioPlayer.isBufferPaused, !needsSynthesisOnResume, currentClip != nil {
            do {
                try audioPlayer.resume()
                state.status = .playing
                startSyncTimer()
                publish()
                schedulePrefetch(afterChapter: chapterIndex, segment: segmentIndex)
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
        prefetcher.clearAll()
        persist { $0.ttsRateMultiplier = rate }
        restartAtCurrentWord()
    }

    func setVoiceIdentifier(_ identifier: String?) {
        let resolved = KokoroVoiceCatalog.resolve(identifier).id
        guard resolved != state.voiceIdentifier else { return }
        state.voiceIdentifier = resolved
        prefetcher.clearAll()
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
            changed = true
        }
        guard changed else { return }
        prefetcher.clearAll()
        restartAtCurrentWord()
    }

    private func persist(_ change: (inout AISettings) -> Void) {
        var settings = loadSettings()
        change(&settings)
        saveSettings(settings)
        NotificationCenter.default.post(name: .ttsSettingsDidChange, object: self)
    }

    private func restartAtCurrentWord() {
        guard state.isPresented, !reachedEnd else {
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

    private func cancelSpeech(cancelPrefetch: Bool) {
        generation &+= 1
        activeSynthesisTask?.cancel()
        activeSynthesisTask = nil
        if cancelPrefetch {
            prefetcher.cancelTasks()
        }
        systemVoiceTTS?.stop()
        audioPlayer.stopBuffer()
        currentClip = nil
        activeTimingIndex = nil
        finishedWhilePaused = false
        state.statusDetail = nil
    }

    private func move(chapter: Int, segment: Int, offset: Int, play: Bool, preservePrefetch: Bool, cause: TTSRepaintCause) {
        guard state.isPresented else { return }
        cancelSpeech(cancelPrefetch: !preservePrefetch)
        guard let position = TTSTextPlanner.nextSpeakablePosition(
            chapter: chapter, segment: segment, utf16Offset: offset, in: chapters
        ) else {
            finishAtEnd()
            return
        }
        chapterIndex = position.chapter
        segmentIndex = position.segment
        utf16Offset = position.offset
        currentSliceStartOffset = position.offset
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
            beginSynthesizingCurrentSegment()
        } else {
            stopSyncTimer()
        }
        publish()
    }

    private func beginSynthesizingCurrentSegment() {
        let gen = generation
        let chapter = chapterIndex
        let segment = segmentIndex
        let sliceOffset = utf16Offset
        let segmentModel = chapters[chapter].segments[segment]
        let sliceText = (segmentModel.text as NSString).substring(from: sliceOffset)
        if AppEnvironment.current.tts == .systemOnly {
            speakWithSystemVoice(sliceText: sliceText, sliceOffset: sliceOffset, generation: gen)
            return
        }
        let key = TTSPrefetchController.Key(
            chapter: chapter, segment: segment, offset: sliceOffset,
            voiceID: activeVoiceID, rate: state.rate
        )

        // 1. Instant hit from completed lookahead cache.
        if let cached = prefetcher.takeCached(for: key) {
            playClip(cached, generation: gen)
            return
        }

        // 2. Join already-running prefetch for this exact key instead of discarding partial work.
        let joinedTask = prefetcher.joinOrCancelInFlight(for: key)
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
                        sliceText: sliceText,
                        sliceUTF16Offset: sliceOffset,
                        voiceID: voiceID,
                        rate: rate
                    )
                }
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.generation == gen,
                          self.state.isPresented, self.state.status == .playing else { return }
                    self.activeSynthesisTask = nil
                    self.playClip(clip, generation: gen)
                }
            } catch is CancellationError {
                return
            } catch let error as KokoroServiceError {
                guard !Task.isCancelled else { return }
                await MainActor.run { [weak self] in
                    guard let self, self.generation == gen,
                          self.state.isPresented, self.state.status == .playing else { return }
                    self.activeSynthesisTask = nil
                    switch error {
                    case .unpronounceableText:
                        self.advanceAfterCurrentSegment()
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
        advanceAfterCurrentSegment()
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
        guard state.isPresented, state.status == .playing, activeSynthesisTask != nil, !audioPlayer.hasScheduledBuffer else { return }
        let gen = generation
        let svc = service
        Task { [weak self] in
            let current = await svc.currentStatus()
            await MainActor.run { [weak self] in
                guard let self, self.generation == gen, self.state.isPresented,
                      self.state.status == .playing, self.activeSynthesisTask != nil,
                      !self.audioPlayer.hasScheduledBuffer else { return }
                if case .preparing(let message) = current {
                    self.state.statusDetail = message
                    self.publish()
                }
            }
        }
    }

    // MARK: - Clip Playback

    private func playClip(_ clip: KokoroSynthesizedClip, generation gen: UInt64) {
        guard gen == generation, state.isPresented, state.status == .playing else { return }
        state.statusDetail = nil

        guard !clip.samples.isEmpty, clip.sampleRate > 0 else {
            advanceAfterCurrentSegment()
            return
        }

        do {
            try audioPlayer.play(clip: clip) { [weak self] in
                guard let self, gen == self.generation, self.state.isPresented else { return }
                if self.state.status == .playing {
                    self.advanceAfterCurrentSegment()
                } else if self.state.status == .paused {
                    self.audioPlayer.markBufferFinishedWhilePaused()
                    self.finishedWhilePaused = true
                }
            }
            emitFirstAudioIfNeeded(engine: "kokoro")
            currentClip = clip
            activeTimingIndex = nil
            finishedWhilePaused = false
            needsSynthesisOnResume = false

            if let firstWord = clip.timings.first {
                activeTimingIndex = 0
                utf16Offset = firstWord.utf16Range.location
                wordRange = firstWord.utf16Range.nsRange
                highlight(.advance)
            }
            consecutiveSynthesisFailures = 0
            startSyncTimer()
            publish()
            schedulePrefetch(afterChapter: chapterIndex, segment: segmentIndex)
        } catch {
            handleSynthesisFailure("Read Aloud paused: \(error.localizedDescription)")
        }
    }

    private func advanceAfterCurrentSegment() {
        guard chapters.indices.contains(chapterIndex),
              chapters[chapterIndex].segments.indices.contains(segmentIndex) else {
            finishAtEnd()
            return
        }
        let length = chapters[chapterIndex].segments[segmentIndex].utf16Length
        move(chapter: chapterIndex, segment: segmentIndex, offset: length, play: true, preservePrefetch: true, cause: .advance)
    }

    private func schedulePrefetch(afterChapter chapter: Int, segment: Int) {
        guard state.isPresented, state.status == .playing else { return }
        prefetcher.scheduleLookahead(
            afterChapter: chapter,
            segment: segment,
            chapters: chapters,
            voiceID: activeVoiceID,
            rate: state.rate,
            service: service,
            isStillActive: { [weak self] in self?.state.isPresented ?? false }
        )
    }

    private func handleAudioConfigurationChange() {
        // If we are still downloading or synthesizing the first clip, let synthesis finish
        // and connect cleanly to the new output route when playClip runs.
        guard audioPlayer.hasScheduledBuffer || currentClip != nil else { return }
        audioPlayer.invalidateForRouteChange()
        needsSynthesisOnResume = true
        stopSyncTimer()
        guard state.isPresented, state.status == .playing else { return }
        move(chapter: chapterIndex, segment: segmentIndex, offset: utf16Offset, play: true, preservePrefetch: true, cause: .repaint)
    }

    // MARK: - Word Highlight & Elapsed Time Sync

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
              let clip = currentClip,
              chapters.indices.contains(chapterIndex),
              chapters[chapterIndex].segments.indices.contains(segmentIndex),
              let playbackSec = audioPlayer.currentPlaybackTime() else { return }

        var shouldPublish = false
        if let idx = KokoroWordAligner.activeWordIndex(at: playbackSec, in: clip.timings, leadSeconds: 0),
           forceHighlight || idx != activeTimingIndex {
            activeTimingIndex = idx
            let timing = clip.timings[idx]
            utf16Offset = timing.utf16Range.location
            wordRange = timing.utf16Range.nsRange
            highlight(cause)
            shouldPublish = true
        }

        let chapter = chapters[chapterIndex]
        let segment = chapter.segments[segmentIndex]
        let startBase = chapter.baseTime(segmentIndex: segmentIndex, utf16Offset: currentSliceStartOffset)
        let endBase = chapter.baseTime(segmentIndex: segmentIndex, utf16Offset: segment.utf16Length)
        let duration = max(clip.rawAudioDuration, 0.001)
        let fraction = min(max(playbackSec / duration, 0), 1)
        let projected = startBase + fraction * max(endBase - startBase, 0)
        if abs(projected - state.elapsed) >= 0.05 || shouldPublish {
            state.elapsed = max(state.elapsed, projected)
            shouldPublish = true
        }
        if shouldPublish { publish() }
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
                self.advanceAfterCurrentSegment()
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
    }
}
