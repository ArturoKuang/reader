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
    var mode = TTSReadingMode.audio
    var status = TTSPlaybackState.idle
    var chapterIndex = 0
    var chapterTitle = ""
    /// Transient loading status shown while Kokoro downloads or warms up.
    var statusDetail: String?
    /// Position in the current chapter, in 1.0x seconds, so it does not jump with speed.
    var elapsed: TimeInterval = 0
    var duration: TimeInterval = 0
    /// Base Read Aloud rate chosen by the user.
    var baseRate = 1.0
    /// Effective Read Aloud rate (may be ramped above `baseRate` when speed ramping is active).
    var rate = 1.0
    var voiceIdentifier: String?
    var autoScrollEnabled = true
    /// True when a sibling audiobook file was discovered next to the open book.
    var isAudiobookAvailable = false
    /// True when Read Aloud is currently playing the sibling audiobook instead of Kokoro TTS.
    var isUsingAudiobook = false
    /// Display label for the sibling audiobook in the voice menu.
    var audiobookLabel: String?
    var spotlightEnabled = false
    var rampEnabled = false
    var rampTargetRate = 1.5
    var baseWPM = ReadingPacerTiming.defaultWPM
    var effectiveWPM = ReadingPacerTiming.defaultWPM
    var rampTargetWPM = ReadingPacerTiming.defaultRampTargetWPM

    var progress: Double { duration > 0 ? min(max(elapsed / duration, 0), 1) : 0 }
}

/// Drives on-device Kokoro-82M synthesis (`KokoroEngineService`) and `TTSAudioPlayer`
/// playback through a document's chapter plans with gapless lookahead prefetching
/// and latency-compensated, sample-accurate word highlighting.
@MainActor
final class TTSEngine {
    static let bottomInset: CGFloat = 110

    weak var bridge: TTSDocumentBridge?
    var documentPath: String?
    /// Optional domain/concept words (e.g. from Vault `concepts.md`) that receive extra dwell in Silent Pacer.
    var emphasizedTerms: Set<String> = []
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
    private let audiobook: AudiobookSessionController
    private let prefetch = TTSPrefetchController()

    private var statusObserver: NSObjectProtocol?
    private var settingsObserver: NSObjectProtocol?
    private var willStartObserver: NSObjectProtocol?
    private var activeSynthesisTask: Task<Void, Never>?
    private var audiobookPrepareTask: Task<Void, Never>?
    private var discoveredAudiobook: AudiobookMedia?
    private var audiobookPreparedPath: String?
    private var audiobookFailedPath: String?
    private var lastAudiobookWord: AudiobookAlignedWord?

    /// The page being synthesized or played.
    private var currentPage: TTSSynthesisPage?
    private var currentClip: KokoroSynthesizedClip?
    /// Word clock of `currentClip`.
    private var timeline: TTSPageTimeline?
    /// Index into `timeline.words`.
    private var activeTimingIndex: Int?
    private var wordRange: NSRange?
    private var finishedWhilePaused = false
    private var needsSynthesisOnResume = false
    private var hasEmittedFirstAudio = false
    #if DEBUG
    private var systemVoiceTTS: SystemVoiceTTS?
    #endif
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
    /// Accumulated active playing time for gradual speed ramping (paused time does not count).
    private var activeRampSeconds: TimeInterval = 0
    private var lastRampTickUptime: TimeInterval?
    /// Silent Visual Pacer per-word schedule for the current segment.
    private var pacerSteps: [PacedWordStep] = []
    private var pacerStepIndex = 0
    private var pacerSegmentElapsed: TimeInterval = 0
    private var pacerLastTickUptime: TimeInterval?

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
        self.audiobook = AudiobookSessionController(volume: volume)

        audioPlayer.onConfigurationChange = { [weak self] in
            self?.handleAudioConfigurationChange()
        }
        audiobook.onReachedEnd = { [weak self] in
            self?.finishAtEnd()
        }
        audiobook.onStatusDetailChange = { [weak self] detail in
            guard let self, self.state.isPresented, self.state.isUsingAudiobook else { return }
            self.state.statusDetail = detail
            self.publish()
        }
        audiobook.onPlaybackFailed = { [weak self] reason in
            self?.fallbackFromAudiobook(reason: reason)
        }
        audiobook.onSeekCompleted = { [weak self] in
            guard let self, self.state.isPresented, self.state.isUsingAudiobook else { return }
            self.syncPositionFromAudiobook(cause: nil, forceHighlight: true)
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
        audiobookPrepareTask?.cancel()
        if let statusObserver { NotificationCenter.default.removeObserver(statusObserver) }
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        if let willStartObserver { NotificationCenter.default.removeObserver(willStartObserver) }
    }

    // MARK: - Session

    /// Opens the player at `anchor` in `mode`, or jumps there if it is already open.
    func open(from anchor: TTSStartAnchor, mode: TTSReadingMode = .audio) {
        if state.isPresented {
            announceStart()
            if state.mode != mode {
                applyModeConfiguration(mode)
            }
            start(from: anchor, refreshViewport: true)
            return
        }
        guard let bridge else {
            onToast?("Read Aloud isn't available for this document yet")
            return
        }
        announceStart()
        // Start warming the cached Core ML model in parallel while chapters are extracted,
        // unless this book has a sibling audiobook that will be used instead.
        if mode == .audio, AppEnvironment.current.tts != .systemOnly {
            let settings = loadSettings()
            let willUseAudiobook = settings.ttsPreferAudiobook
                && documentPath.flatMap({ AudiobookDiscovery.discover(forBookPath: $0, fs: AppEnvironment.current.fs) }) != nil
            if !willUseAudiobook {
                let preferredVoice = settings.ttsVoiceIdentifier
                let svc = service
                Task { await svc.prewarmIfCached(preferredVoiceID: preferredVoice) }
            }
        }
        hasEmittedFirstAudio = false

        generation &+= 1
        let request = generation
        isLoading = true
        bridge.buildTTSChapters { [weak self] plans in
            guard let self, self.isLoading, self.generation == request else { return }
            self.isLoading = false
            self.present(plans, from: anchor, mode: mode)
        }
    }

    private func announceStart() {
        NotificationCenter.default.post(name: .readerTTSWillStart, object: self)
    }

    private func present(_ plans: [TTSChapterPlan], from anchor: TTSStartAnchor, mode: TTSReadingMode) {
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
        prefetch.clearCache()
        let foundAudiobook = documentPath.flatMap {
            AudiobookDiscovery.discover(forBookPath: $0, fs: AppEnvironment.current.fs)
        }
        discoveredAudiobook = foundAudiobook
        audiobookPreparedPath = nil
        audiobookFailedPath = nil
        lastAudiobookWord = nil
        let useAudiobook = mode == .audio && foundAudiobook != nil && settings.ttsPreferAudiobook
        resetRampClock()
        let resolvedVoice = KokoroVoiceCatalog.resolve(settings.ttsVoiceIdentifier).id
        let baseRate = TTSRateMapper.clampedMultiplier(settings.ttsRateMultiplier)
        let baseWPM = ReadingPacerTiming.clampedWPM(settings.pacerWPM)
        let spotlight = mode == .pacer ? settings.pacerSpotlightEnabled : settings.ttsSpotlightEnabled
        let rampEnabled = mode == .pacer ? settings.pacerRampEnabled : settings.ttsRampEnabled
        state = TTSEngineState(
            isPresented: true,
            mode: mode,
            baseRate: baseRate,
            rate: baseRate,
            voiceIdentifier: resolvedVoice,
            isAudiobookAvailable: foundAudiobook != nil,
            isUsingAudiobook: useAudiobook,
            audiobookLabel: foundAudiobook?.menuLabel,
            spotlightEnabled: spotlight,
            rampEnabled: rampEnabled,
            rampTargetRate: TTSRateMapper.clampedMultiplier(settings.ttsRampTargetRate),
            baseWPM: baseWPM,
            effectiveWPM: baseWPM,
            rampTargetWPM: ReadingPacerTiming.clampedWPM(settings.pacerRampTargetWPM)
        )
        bridge?.onManualScrollDuringTTS = { [weak self] in self?.userDidManuallyScroll() }
        bridge?.setTTSBottomInset(Self.bottomInset)
        bridge?.setTTSSpotlight(spotlight)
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
        prefetch.clearCache()
        isolatedSegments = [:]
        audioPlayer.stopEngine()
        audiobook.stop()
        audiobookPreparedPath = nil
        audiobookFailedPath = nil
        discoveredAudiobook = nil
        lastAudiobookWord = nil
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
        resetRampClock()
        clearPacerState()
        state = TTSEngineState(baseRate: state.baseRate, rate: state.baseRate, voiceIdentifier: state.voiceIdentifier)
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
        pauseRampClock()
        if pendingViewportStart != nil {
            state.status = .paused
            publish()
            return
        }
        if state.mode == .pacer {
            advancePacerClock(allowSegmentAdvance: false)
            pacerLastTickUptime = nil
            state.status = .paused
            stopSyncTimer()
            publish()
            return
        }
        refreshFromPlaybackClock(forceHighlight: false, cause: nil)
        state.status = .paused
        state.statusDetail = nil
        stopSyncTimer()
        if state.isUsingAudiobook {
            audiobook.pause()
            publish()
            return
        }
        #if DEBUG
        if AppEnvironment.current.tts == .systemOnly {
            systemVoiceTTS?.pause()
            publish()
            return
        }
        #endif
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
        if state.isUsingAudiobook {
            if let media = discoveredAudiobook, audiobookPreparedPath == media.audioPath {
                state.status = .playing
                resumeRampClock()
                audiobook.play(rate: state.rate)
                startSyncTimer()
                publish()
                return
            }
            speakFrom(chapterIndex: chapterIndex, segmentIndex: segmentIndex, utf16Offset: utf16Offset, cause: .advance)
            return
        }
        if state.mode == .pacer {
            state.status = .playing
            resumeRampClock()
            if pacerSteps.isEmpty {
                startPacerForCurrentSegment(atOffset: utf16Offset)
            } else {
                pacerLastTickUptime = ProcessInfo.processInfo.systemUptime
                startSyncTimer()
            }
            publish()
            return
        }
        if finishedWhilePaused {
            finishedWhilePaused = false
            advanceAfterCurrentPage()
            return
        }
        #if DEBUG
        if AppEnvironment.current.tts == .systemOnly, systemVoiceTTS?.resume() == true {
            state.status = .playing
            resumeRampClock()
            publish()
            return
        }
        #endif
        if audioPlayer.hasScheduledBuffer, audioPlayer.isBufferPaused, !needsSynthesisOnResume, currentClip != nil {
            do {
                try audioPlayer.resume()
                state.status = .playing
                resumeRampClock()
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

    /// Where the sentence being read is in the document. A long sentence is read in clauses, so they are put together again.
    var spokenSentence: TTSSegmentLocator? {
        guard state.isPresented, chapters.indices.contains(chapterIndex) else { return nil }
        return chapters[chapterIndex].sentence(at: segmentIndex)
    }

    /// Jumps backward (`-1`) or forward (`+1`) by one sentence cleanly.
    func stepSentence(delta: Int) {
        guard state.isPresented, !chapters.isEmpty, delta != 0 else { return }
        var targetChapter = chapterIndex
        var targetSegment = segmentIndex + delta
        while targetSegment < 0 {
            guard targetChapter > 0 else {
                targetSegment = 0
                break
            }
            targetChapter -= 1
            targetSegment += chapters[targetChapter].segments.count
        }
        while targetChapter < chapters.count, targetSegment >= chapters[targetChapter].segments.count {
            if targetChapter + 1 >= chapters.count {
                finishAtEnd()
                return
            }
            targetSegment -= chapters[targetChapter].segments.count
            targetChapter += 1
        }
        move(
            chapter: targetChapter,
            segment: max(0, targetSegment),
            offset: 0,
            play: state.status == .playing,
            preservePrefetch: false,
            cause: .jump
        )
    }

    /// Skips wall-clock seconds at the current speed.
    func skip(bySeconds delta: TimeInterval) {
        guard state.isPresented else { return }
        if state.isUsingAudiobook {
            guard let media = discoveredAudiobook, audiobookPreparedPath == media.audioPath else { return }
            pendingViewportStart = nil
            state.autoScrollEnabled = true
            bridge?.clearTTSSelection()
            let newTime = audiobook.skip(bySeconds: delta, nearChapter: chapterIndex, nearSegment: segmentIndex)
            if delta > 0, audiobook.duration > 0, newTime >= audiobook.duration - 0.1 {
                finishAtEnd()
                return
            }
            reachedEnd = false
            syncPositionFromAudiobook(cause: .jump, forceHighlight: true)
            return
        }
        guard let target = TTSTimeEstimator.skip(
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
        guard state.isPresented else { return }
        if state.isUsingAudiobook {
            guard let media = discoveredAudiobook, audiobookPreparedPath == media.audioPath else { return }
            reachedEnd = false
            pendingViewportStart = nil
            state.autoScrollEnabled = true
            bridge?.clearTTSSelection()
            _ = audiobook.seek(toFraction: fraction, chapterIndex: chapter, nearSegment: segmentIndex)
            syncPositionFromAudiobook(cause: .jump, forceHighlight: true)
            return
        }
        guard let target = TTSTimeEstimator.seek(toFraction: fraction, chapterIndex: chapter, in: chapters) else { return }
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

    func setMode(_ mode: TTSReadingMode) {
        guard state.isPresented, state.mode != mode else { return }
        applyModeConfiguration(mode)
        restartAtCurrentWord()
    }

    private func applyModeConfiguration(_ mode: TTSReadingMode) {
        let settings = loadSettings()
        if state.isUsingAudiobook {
            audiobook.stop()
            audiobookPreparedPath = nil
        }
        state.mode = mode
        state.isUsingAudiobook = mode == .audio && settings.ttsPreferAudiobook
            && discoveredAudiobook != nil && discoveredAudiobook?.audioPath != audiobookFailedPath
        resetRampClock()
        clearPacerState()
        state.spotlightEnabled = mode == .pacer ? settings.pacerSpotlightEnabled : settings.ttsSpotlightEnabled
        state.rampEnabled = mode == .pacer ? settings.pacerRampEnabled : settings.ttsRampEnabled
        state.rate = state.baseRate
        state.effectiveWPM = state.baseWPM
        bridge?.setTTSSpotlight(state.spotlightEnabled)
    }

    func setSpotlight(_ enabled: Bool) {
        guard state.isPresented else { return }
        state.spotlightEnabled = enabled
        bridge?.setTTSSpotlight(enabled)
        let isPacer = state.mode == .pacer
        persist {
            if isPacer { $0.pacerSpotlightEnabled = enabled } else { $0.ttsSpotlightEnabled = enabled }
        }
        publish()
    }

    func setRampEnabled(_ enabled: Bool) {
        guard state.isPresented else { return }
        state.rampEnabled = enabled
        resetRampClock()
        if state.status == .playing { resumeRampClock() }
        if !enabled {
            state.rate = state.baseRate
            if state.isUsingAudiobook { audiobook.setRate(state.rate) }
            state.effectiveWPM = state.baseWPM
        }
        let isPacer = state.mode == .pacer
        persist {
            if isPacer { $0.pacerRampEnabled = enabled } else { $0.ttsRampEnabled = enabled }
        }
        publish()
    }

    func setRampTargetRate(_ target: Double) {
        let clamped = TTSRateMapper.clampedMultiplier(target)
        state.rampTargetRate = clamped
        persist { $0.ttsRampTargetRate = clamped }
        updateRampedSpeedIfNeeded()
        publish()
    }

    func setRampTargetWPM(_ target: Int) {
        let clamped = ReadingPacerTiming.clampedWPM(target)
        state.rampTargetWPM = clamped
        persist { $0.pacerRampTargetWPM = clamped }
        updateRampedSpeedIfNeeded()
        publish()
    }

    func setPacerWPM(_ wpm: Int) {
        let clamped = ReadingPacerTiming.clampedWPM(wpm)
        guard clamped != state.baseWPM || clamped != state.effectiveWPM else { return }
        state.baseWPM = clamped
        state.effectiveWPM = clamped
        resetRampClock()
        if state.status == .playing { resumeRampClock() }
        persist { $0.pacerWPM = clamped }
        if state.mode == .pacer {
            restartAtCurrentWord()
        } else {
            publish()
        }
    }

    func setRateMultiplier(_ multiplier: Double) {
        let rate = TTSRateMapper.clampedMultiplier(multiplier)
        guard rate != state.baseRate || rate != state.rate else { return }
        refreshFromPlaybackClock(forceHighlight: false)
        state.baseRate = rate
        state.rate = rate
        resetRampClock()
        if state.status == .playing { resumeRampClock() }
        persist { $0.ttsRateMultiplier = rate }
        if state.isUsingAudiobook {
            audiobook.setRate(rate)
            publish()
            return
        }
        prefetch.clearCache()
        restartAtCurrentWord()
    }

    func setVoiceIdentifier(_ identifier: String?) {
        if AudiobookVoiceSelection.isAudiobook(identifier) {
            setPreferAudiobook(true)
            return
        }
        let resolved = KokoroVoiceCatalog.resolve(identifier).id
        let switchingFromAudiobook = state.isUsingAudiobook
        guard resolved != state.voiceIdentifier || switchingFromAudiobook else { return }
        if switchingFromAudiobook {
            audiobook.stop()
            audiobookPreparedPath = nil
            state.isUsingAudiobook = false
        }
        state.voiceIdentifier = resolved
        frameBudget = KokoroFrameBudget()
        prefetch.clearCache()
        persist {
            $0.ttsVoiceIdentifier = resolved
            if switchingFromAudiobook { $0.ttsPreferAudiobook = false }
        }
        restartAtCurrentWord()
    }

    /// Toggles using a sibling audiobook instead of Kokoro TTS when available.
    func setPreferAudiobook(_ prefer: Bool) {
        persist { $0.ttsPreferAudiobook = prefer }
        guard state.isPresented, state.mode == .audio else { return }
        if prefer {
            audiobookFailedPath = nil
            if discoveredAudiobook == nil, let documentPath {
                discoveredAudiobook = AudiobookDiscovery.discover(forBookPath: documentPath, fs: AppEnvironment.current.fs)
                state.isAudiobookAvailable = discoveredAudiobook != nil
                state.audiobookLabel = discoveredAudiobook?.menuLabel
            }
            guard discoveredAudiobook != nil else {
                onToast?("No audiobook found next to this book")
                publish()
                return
            }
            guard !state.isUsingAudiobook else {
                publish()
                return
            }
            state.isUsingAudiobook = true
            restartAtCurrentWord()
        } else {
            guard state.isUsingAudiobook else {
                publish()
                return
            }
            audiobook.stop()
            audiobookPreparedPath = nil
            state.isUsingAudiobook = false
            restartAtCurrentWord()
        }
    }

    private func applyExternalSettingsChange() {
        let saved = loadSettings()
        let rate = TTSRateMapper.clampedMultiplier(saved.ttsRateMultiplier)
        let voice = KokoroVoiceCatalog.resolve(saved.ttsVoiceIdentifier).id
        if saved.ttsPreferAudiobook, discoveredAudiobook == nil, let documentPath {
            discoveredAudiobook = AudiobookDiscovery.discover(forBookPath: documentPath, fs: AppEnvironment.current.fs)
            state.isAudiobookAvailable = discoveredAudiobook != nil
            state.audiobookLabel = discoveredAudiobook?.menuLabel
        }
        let isBrokenAudio = discoveredAudiobook != nil && discoveredAudiobook?.audioPath == audiobookFailedPath
        let wantAudiobook = state.mode == .audio && saved.ttsPreferAudiobook && discoveredAudiobook != nil && !isBrokenAudio
        var changed = false
        var rateOnlyChange = false
        if abs(rate - state.baseRate) > 0.0001 {
            refreshFromPlaybackClock(forceHighlight: false)
            state.baseRate = rate
            state.rate = rate
            changed = true
            rateOnlyChange = true
        }
        if voice != state.voiceIdentifier {
            state.voiceIdentifier = voice
            frameBudget = KokoroFrameBudget()
            changed = true
            rateOnlyChange = false
        }
        if state.isPresented, wantAudiobook != state.isUsingAudiobook {
            if !wantAudiobook {
                audiobook.stop()
                audiobookPreparedPath = nil
            }
            state.isUsingAudiobook = wantAudiobook
            changed = true
            rateOnlyChange = false
        }
        guard changed else { return }
        if rateOnlyChange, state.isUsingAudiobook {
            audiobook.setRate(rate)
            publish()
            return
        }
        prefetch.clearCache()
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
        onToast?("The page stays where you put it. “Back to the voice” in the player follows along again.")
        publish()
    }

    // MARK: - Queue & Synthesis

    private var activeVoiceID: String {
        KokoroVoiceCatalog.resolve(state.voiceIdentifier).id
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

    private func cancelSpeech(cancelPrefetch: Bool) {
        generation &+= 1
        activeSynthesisTask?.cancel()
        activeSynthesisTask = nil
        audiobookPrepareTask?.cancel()
        audiobookPrepareTask = nil
        if cancelPrefetch {
            prefetch.cancelTasks()
        }
        #if DEBUG
        systemVoiceTTS?.stop()
        #endif
        audioPlayer.stopBuffer()
        audiobook.pause()
        currentPage = nil
        currentClip = nil
        timeline = nil
        activeTimingIndex = nil
        finishedWhilePaused = false
        pendingViewportStart = nil
        state.statusDetail = nil
    }

    /// `continuation` is true when this follows the previous page, which takes the steady
    /// budget the prefetch planned with. Anything else starts with a short opening page.
    private func move(
        chapter: Int, segment: Int, offset: Int, play: Bool, preservePrefetch: Bool,
        cause: TTSRepaintCause, continuation: Bool = false
    ) {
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
        if state.isUsingAudiobook, let media = discoveredAudiobook {
            if play { resumeRampClock() } else { pauseRampClock() }
            startAudiobook(media: media, play: play)
            publish()
            return
        }
        if play {
            resumeRampClock()
            updateRampedSpeedIfNeeded()
            if state.mode == .pacer {
                startPacerForCurrentSegment(atOffset: utf16Offset)
            } else {
                beginSynthesizingCurrentPage(budget: continuation ? .steady : openingBudget)
            }
        } else {
            pauseRampClock()
            clearPacerState()
            stopSyncTimer()
        }
        publish()
    }

    private func beginSynthesizingCurrentPage(budget: TTSPageBudget) {
        let gen = generation
        #if DEBUG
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
        #endif
        guard let page = plannedPage(chapter: chapterIndex, segment: segmentIndex, offset: utf16Offset, budget: budget) else {
            advanceAfterCurrentPage()
            return
        }
        currentPage = page
        let voiceID = activeVoiceID
        let rate = state.rate
        let key = TTSPrefetchController.Key(page: page, voiceID: voiceID, rate: rate)

        // 1. Instant hit from completed lookahead cache.
        if let cached = prefetch.takeCached(for: key) {
            playClip(cached, page: page, generation: gen)
            return
        }

        // 2. Join already-running prefetch for this exact key instead of discarding partial work.
        let joinedTask = prefetch.takeInFlightTask(for: key)
        let spokenText = joinedTask == nil ? TTSSpeechTextPreparation.spokenText(for: page) : ""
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
                        displayText: page.text,
                        spokenText: spokenText,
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

    // MARK: - Playback & Lookahead

    private func playClip(_ clip: KokoroSynthesizedClip, page: TTSSynthesisPage, generation gen: UInt64) {
        guard gen == generation, state.isPresented, state.status == .playing else { return }
        state.statusDetail = nil

        guard !clip.samples.isEmpty, clip.sampleRate > 0 else {
            advanceAfterCurrentPage()
            return
        }

        do {
            try audioPlayer.play(clip: clip) { [weak self] in
                guard let self, gen == self.generation, self.state.isPresented else { return }
                if self.state.status == .playing {
                    self.advanceAfterCurrentPage()
                } else if self.state.status == .paused {
                    self.audioPlayer.markBufferFinishedWhilePaused()
                    self.finishedWhilePaused = true
                }
            }

            let clock = TTSPageTimeline(page: page, pageTimings: clip.timings, rawDuration: clip.rawAudioDuration)
            currentClip = clip
            timeline = clock
            activeTimingIndex = nil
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

    private func advanceAfterCurrentPage() {
        // Read before `move`, which clears the current page.
        let end: (chapter: Int, segment: Int, offset: Int)
        if let currentPage {
            let last = chapters[currentPage.chapterIndex].segments[currentPage.lastSegmentIndex]
            end = (currentPage.chapterIndex, currentPage.lastSegmentIndex, last.utf16Length)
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

    private func schedulePrefetch(after page: TTSSynthesisPage) {
        guard state.isPresented, state.status == .playing else { return }
        prefetch.scheduleLookahead(
            after: page,
            chapters: chapters,
            isolated: isolatedSegments,
            voiceID: activeVoiceID,
            rate: state.rate,
            service: service,
            isStillActive: { [weak self] in self?.state.isPresented == true },
            onFailure: { [weak self] failedPage, error in
                guard let self else { return false }
                guard Self.shouldIsolate(failedPage, after: error) else { return true }
                self.isolate(failedPage)
                // Later targets were planned around the failed page. Plan them again so the
                // single-segment pages are ready before the playing page ends. Without a
                // buffer, the page being synthesized schedules this itself.
                if self.audioPlayer.hasScheduledBuffer, let currentPage = self.currentPage {
                    self.schedulePrefetch(after: currentPage)
                }
                return false
            }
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
                self?.handleSyncTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        syncTimer = timer
    }

    private func handleSyncTick() {
        guard state.status == .playing else { return }
        if state.mode == .pacer {
            advancePacerClock(allowSegmentAdvance: true)
        } else {
            if state.isUsingAudiobook { updateRampedSpeedIfNeeded() }
            refreshFromPlaybackClock(forceHighlight: false)
        }
    }

    // MARK: - Speed Ramping & Silent Pacer

    private func resetRampClock() {
        activeRampSeconds = 0
        lastRampTickUptime = nil
    }

    private func resumeRampClock() {
        if lastRampTickUptime == nil {
            lastRampTickUptime = ProcessInfo.processInfo.systemUptime
        }
    }

    private func pauseRampClock() {
        accumulateRampSeconds()
        lastRampTickUptime = nil
    }

    private func accumulateRampSeconds() {
        guard let last = lastRampTickUptime else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now > last {
            activeRampSeconds += (now - last)
        }
        lastRampTickUptime = now
    }

    private func updateRampedSpeedIfNeeded() {
        accumulateRampSeconds()
        guard state.rampEnabled else { return }
        if state.mode == .pacer {
            let nextWPM = ReadingPacerTiming.effectiveWPM(
                baseWPM: state.baseWPM,
                elapsedReadingSeconds: activeRampSeconds,
                rampEnabled: true,
                targetWPM: state.rampTargetWPM
            )
            if nextWPM != state.effectiveWPM {
                state.effectiveWPM = nextWPM
            }
        } else {
            let nextRate = ReadingPacerTiming.effectiveAudioRate(
                baseRate: state.baseRate,
                elapsedReadingSeconds: activeRampSeconds,
                rampEnabled: true,
                targetRate: state.rampTargetRate
            )
            if abs(nextRate - state.rate) > 0.001 {
                state.rate = nextRate
                if state.isUsingAudiobook { audiobook.setRate(nextRate) }
            }
        }
    }

    private func clearPacerState() {
        pacerSteps = []
        pacerStepIndex = 0
        pacerSegmentElapsed = 0
        pacerLastTickUptime = nil
    }

    private func startPacerForCurrentSegment(atOffset offset: Int) {
        guard chapters.indices.contains(chapterIndex),
              chapters[chapterIndex].segments.indices.contains(segmentIndex) else {
            finishAtEnd()
            return
        }
        updateRampedSpeedIfNeeded()
        let segment = chapters[chapterIndex].segments[segmentIndex]
        let steps = ReadingPacerTiming.wordTimeline(
            for: segment,
            wpm: state.effectiveWPM,
            emphasizedTerms: emphasizedTerms
        )
        pacerSteps = steps
        let matchedIndex = steps.firstIndex { $0.wordRange.location <= offset && offset < $0.wordRange.end }
            ?? steps.firstIndex { $0.wordRange.location >= offset }
            ?? 0
        pacerStepIndex = matchedIndex
        pacerSegmentElapsed = steps.indices.contains(matchedIndex) ? steps[matchedIndex].startOffset : 0
        pacerLastTickUptime = ProcessInfo.processInfo.systemUptime
        if steps.indices.contains(matchedIndex) {
            let step = steps[matchedIndex]
            utf16Offset = step.wordRange.location
            wordRange = step.wordRange.nsRange
            highlight(.advance)
        }
        startSyncTimer()
    }

    private func advancePacerClock(allowSegmentAdvance: Bool) {
        guard state.mode == .pacer, state.status == .playing, !pacerSteps.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let last = pacerLastTickUptime, now > last {
            pacerSegmentElapsed += (now - last)
        }
        pacerLastTickUptime = now

        let totalDuration = pacerSteps.last?.endOffset ?? 0
        if allowSegmentAdvance, pacerSegmentElapsed >= totalDuration {
            advanceAfterCurrentPage()
            return
        }

        var nextIndex = pacerStepIndex
        while nextIndex + 1 < pacerSteps.count && pacerSegmentElapsed >= pacerSteps[nextIndex].endOffset {
            nextIndex += 1
        }
        var shouldPublish = false
        if nextIndex != pacerStepIndex {
            pacerStepIndex = nextIndex
            let step = pacerSteps[nextIndex]
            utf16Offset = step.wordRange.location
            wordRange = step.wordRange.nsRange
            highlight(.advance)
            shouldPublish = true
        }

        if chapters.indices.contains(chapterIndex) {
            let projected = chapters[chapterIndex].baseTime(segmentIndex: segmentIndex, utf16Offset: utf16Offset)
            if abs(projected - state.elapsed) >= 0.05 || shouldPublish {
                state.elapsed = projected
                shouldPublish = true
            }
        }
        let previousWPM = state.effectiveWPM
        updateRampedSpeedIfNeeded()
        if state.effectiveWPM != previousWPM { shouldPublish = true }
        if shouldPublish { publish() }
    }

    private func stopSyncTimer() {
        syncTimer?.invalidate()
        syncTimer = nil
    }

    /// A nil `cause` paints without ever scrolling, for the last refresh before a pause.
    private func refreshFromPlaybackClock(forceHighlight: Bool, cause: TTSRepaintCause? = .advance) {
        guard state.status == .playing, chapters.indices.contains(chapterIndex) else { return }
        if state.isUsingAudiobook {
            syncPositionFromAudiobook(cause: cause, forceHighlight: forceHighlight)
            if cause != nil {
                audiobook.scheduleLookaheadIfNeeded(
                    currentAudioTime: audiobook.currentTime(),
                    nearChapter: chapterIndex,
                    nearSegment: segmentIndex
                )
            }
            return
        }
        guard let timeline,
              let playbackSec = audioPlayer.currentPlaybackTime() else { return }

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

    private func startAudiobook(media: AudiobookMedia, play: Bool) {
        let gen = generation
        let targetChapter = chapterIndex
        let targetSegment = segmentIndex
        let targetOffset = utf16Offset
        lastAudiobookWord = nil

        if audiobookPreparedPath == media.audioPath {
            audiobook.seekAndPlay(
                chapter: targetChapter,
                segment: targetSegment,
                utf16Offset: targetOffset,
                play: play,
                rate: state.rate
            )
            guard state.isUsingAudiobook else { return }
            if play {
                emitFirstAudioIfNeeded(engine: "audiobook")
                startSyncTimer()
            } else {
                stopSyncTimer()
            }
            updateAudiobookElapsed()
            return
        }

        state.statusDetail = "Loading audiobook…"
        let plansSnapshot = chapters
        audiobookPrepareTask = Task { [weak self] in
            guard let self else { return }
            let ready = await self.audiobook.prepare(media: media, chapters: plansSnapshot)
            guard !Task.isCancelled, self.generation == gen, self.state.isPresented, self.state.isUsingAudiobook else {
                return
            }
            self.audiobookPrepareTask = nil
            guard ready else {
                self.fallbackFromAudiobook(reason: "file is unreadable or still syncing")
                return
            }
            self.audiobookPreparedPath = media.audioPath
            self.state.statusDetail = nil
            if self.audiobook.syncSource == .precomputed, self.audiobook.alignmentIndex.documentCoverage < 0.25 {
                self.onToast?("Audiobook text differs from this edition · Playing audio without word sync")
            }
            // Honor any pause that occurred while prepare() was running.
            let shouldPlay = self.state.status == .playing
            self.audiobook.seekAndPlay(
                chapter: targetChapter,
                segment: targetSegment,
                utf16Offset: targetOffset,
                play: shouldPlay,
                rate: self.state.rate
            )
            guard self.state.isUsingAudiobook else { return }
            if shouldPlay {
                self.emitFirstAudioIfNeeded(engine: "audiobook")
                self.startSyncTimer()
            } else {
                self.stopSyncTimer()
            }
            self.updateAudiobookElapsed()
            self.publish()
        }
    }

    private func fallbackFromAudiobook(reason: String) {
        guard state.isPresented, state.isUsingAudiobook else { return }
        audiobookFailedPath = discoveredAudiobook?.audioPath
        audiobook.stop()
        audiobookPreparedPath = nil
        state.isUsingAudiobook = false
        state.statusDetail = nil
        onToast?("Audiobook unavailable (\(reason)) · Falling back to Kokoro TTS")
        restartAtCurrentWord()
    }

    private func syncPositionFromAudiobook(cause: TTSRepaintCause?, forceHighlight: Bool) {
        var shouldPublish = false
        if let aligned = audiobook.currentAlignedWord(),
           chapters.indices.contains(aligned.chapterIndex),
           chapters[aligned.chapterIndex].segments.indices.contains(aligned.segmentIndex),
           forceHighlight || aligned != lastAudiobookWord {
            lastAudiobookWord = aligned
            chapterIndex = aligned.chapterIndex
            segmentIndex = aligned.segmentIndex
            utf16Offset = aligned.wordRange.location
            wordRange = aligned.wordRange.nsRange
            highlight(cause)
            shouldPublish = true
        } else if audiobook.currentAlignedWord() == nil,
                  let inferred = audiobook.inferredDocumentChapter(atAudioTime: audiobook.currentTime()),
                  chapters.indices.contains(inferred),
                  inferred != chapterIndex {
            chapterIndex = inferred
            segmentIndex = 0
            utf16Offset = 0
            wordRange = nil
            shouldPublish = true
        }
        let prevElapsed = state.elapsed
        let prevDuration = state.duration
        updateAudiobookElapsed()
        if abs(state.elapsed - prevElapsed) >= 0.05 || abs(state.duration - prevDuration) >= 0.5 || shouldPublish {
            publish()
        }
    }

    private func updateAudiobookElapsed() {
        guard chapters.indices.contains(chapterIndex) else { return }
        let timing = audiobook.chapterElapsedAndDuration(forChapter: chapterIndex)
        state.elapsed = timing.elapsed
        state.duration = timing.duration > 0 ? timing.duration : chapters[chapterIndex].estimatedDurationSec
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
        pauseRampClock()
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
        if state.isUsingAudiobook {
            updateAudiobookElapsed()
            state.elapsed = state.duration
        } else {
            resetElapsed()
        }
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
            if !state.isUsingAudiobook {
                state.duration = chapters[chapterIndex].estimatedDurationSec
            } else if state.duration <= 0 {
                state.duration = chapters[chapterIndex].estimatedDurationSec
            }
        }
        onStateChange?(state)
    }

    #if DEBUG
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
                guard let self, self.generation == gen, self.state.isPresented else { return }
                if self.state.status == .playing {
                    self.advanceAfterCurrentPage()
                } else if self.state.status == .paused {
                    self.finishedWhilePaused = true
                }
            }
        )
    }
    #endif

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
