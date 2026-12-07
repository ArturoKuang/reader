import AVFoundation
import CryptoKit
import Foundation
import os
import ReaderCore

/// Drives real audiobook playback (`AVPlayer`) with pre-computed `.sync.json` alignment (#1+#2)
/// and automatic rolling 30-second Parakeet window alignment fallback (#3).
@MainActor
final class AudiobookSessionController {
    static let log = Logger(subsystem: "com.reader.Reader", category: "audiobook")

    enum SyncSource: Equatable {
        case precomputed
        case rollingLive
        case audioOnly
    }

    var onReachedEnd: (() -> Void)?
    var onStatusDetailChange: ((String?) -> Void)?
    var onPlaybackFailed: ((String) -> Void)?
    var onSeekCompleted: (() -> Void)?

    private(set) var media: AudiobookMedia?
    private(set) var duration: TimeInterval = 0
    private(set) var audioChapters: [AudiobookChapterMarker] = []
    var alignmentIndex = AudiobookAlignmentIndex(words: [])
    private(set) var syncSource: SyncSource = .audioOnly
    private(set) var isPlaying = false

    private let volume: Float
    var rate: Double = 1.0
    private var player: AVPlayer?
    private var playerItem: AVPlayerItem?
    private var itemStatusObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var failObserver: NSObjectProtocol?
    private var pendingSeek: (seconds: TimeInterval, play: Bool)?
    private var inFlightSeekTarget: TimeInterval?
    private var seekGeneration: UInt64 = 0
    var chapters: [TTSChapterPlan] = []
    private var matchedChapterMarkers: [Int: AudiobookChapterMarker] = [:]
    var totalDocWords = 0
    var syncMap: AudiobookSyncMap?
    var localCachePath: String?
    var cacheSaveTask: Task<Void, Never>?

    /// Rolling window alignment state (bounded cardinality: at most 1 active task).
    var rollingTask: Task<Void, Never>?
    var rollingGeneration: UInt64 = 0
    var activeRollingIsSnap = false
    var coveredRanges: [(start: Double, end: Double)] = []
    var rollingCooldownUntil: Date = .distantPast
    var sessionGeneration: UInt64 = 0
    static let windowDurationSec: Double = 30.0
    static let windowOverlapSec: Double = 4.0
    static let lookaheadTriggerSec: Double = 12.0

    init(volume: Float = 1) {
        self.volume = volume
    }

    deinit {
        rollingTask?.cancel()
        itemStatusObservation?.invalidate()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let failObserver { NotificationCenter.default.removeObserver(failObserver) }
        player?.pause()
    }

    /// Prepares the AVPlayer, loads embedded `.m4b` chapters, and loads any `.sync.json`.
    /// Returns `false` if the audio file cannot be played (e.g. unsynced placeholder or corrupt file).
    @discardableResult
    func prepare(media: AudiobookMedia, chapters: [TTSChapterPlan]) async -> Bool {
        stop()
        sessionGeneration &+= 1
        let gen = sessionGeneration
        self.media = media
        self.chapters = chapters
        self.totalDocWords = chapters.reduce(0) { $0 + $1.totalWordCount }
        self.coveredRanges = []
        self.rollingCooldownUntil = .distantPast

        let url = URL(fileURLWithPath: media.audioPath)
        let asset = AVURLAsset(url: url)
        let meta = await AudiobookMediaReader.loadMetadata(asset: asset)
        guard !Task.isCancelled, sessionGeneration == gen else { return false }
        guard meta.isPlayable, meta.duration > 0 else {
            Self.log.error("Audiobook not playable: \(media.audioPath, privacy: .public) (playable=\(meta.isPlayable), duration=\(meta.duration))")
            stop()
            return false
        }

        let item = AVPlayerItem(asset: asset)
        item.audioTimePitchAlgorithm = .timeDomain
        let avPlayer = AVPlayer(playerItem: item)
        avPlayer.volume = volume
        self.playerItem = item
        self.player = avPlayer
        self.duration = meta.duration
        self.audioChapters = meta.chapters
        self.matchedChapterMarkers = Self.buildChapterMarkerCache(chapters: chapters, audioChapters: meta.chapters)
        self.localCachePath = AudiobookMediaReader.syncCachePath(forAudioPath: media.audioPath)

        itemStatusObservation = item.observe(\.status, options: [.new, .initial]) { [weak self] observed, _ in
            let status = observed.status
            let errText = observed.error?.localizedDescription
            Task { @MainActor [weak self] in
                guard let self, self.sessionGeneration == gen else { return }
                switch status {
                case .readyToPlay:
                    if let pending = self.pendingSeek {
                        self.pendingSeek = nil
                        self.performSeek(to: pending.seconds)
                    }
                case .failed:
                    let msg = errText ?? "Audiobook playback failed"
                    Self.log.error("AVPlayerItem failed: \(msg, privacy: .public)")
                    self.isPlaying = false
                    self.onPlaybackFailed?(msg)
                case .unknown:
                    break
                @unknown default:
                    break
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.sessionGeneration == gen else { return }
                self.isPlaying = false
                self.onReachedEnd?()
            }
        }
        failObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] note in
            let err = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
            MainActor.assumeIsolated {
                guard let self, self.sessionGeneration == gen else { return }
                self.isPlaying = false
                self.onPlaybackFailed?(err ?? "Audiobook playback interrupted")
            }
        }

        // Primary path (#1 + #2): pre-computed CTC forced-alignment `.sync.json` next to the audiobook.
        let fs = AppEnvironment.current.fs
        if let sidecarPath = media.syncMapPath,
           let loaded = try? AudiobookSyncMap.load(from: sidecarPath, fs: fs) {
            self.syncMap = loaded
            if self.audioChapters.isEmpty, !loaded.chapters.isEmpty {
                self.audioChapters = loaded.chapters
                self.matchedChapterMarkers = Self.buildChapterMarkerCache(chapters: chapters, audioChapters: loaded.chapters)
            }
            let built = await Task.detached(priority: .userInitiated) {
                AudiobookTextAligner.alignBook(syncMap: loaded, chapters: chapters)
            }.value
            guard !Task.isCancelled, sessionGeneration == gen else { return false }
            self.alignmentIndex = built
            self.syncSource = built.isEmpty ? .audioOnly : .precomputed
            return true
        }

        // Secondary cache: previously persisted rolling windows (#3).
        if let cachePath = localCachePath,
           fs.exists(cachePath),
           let cachedMap = try? AudiobookSyncMap.load(from: cachePath, fs: fs) {
            self.syncMap = cachedMap
            let built = await Task.detached(priority: .userInitiated) {
                AudiobookTextAligner.alignBook(syncMap: cachedMap, chapters: chapters)
            }.value
            guard !Task.isCancelled, sessionGeneration == gen else { return false }
            self.alignmentIndex = built
            self.coveredRanges = Self.mergeRanges(built.words.map { ($0.startSec, $0.endSec + 1.0) })
            self.syncSource = .rollingLive
            return true
        }

        self.syncMap = AudiobookSyncMap(
            audioFile: url.lastPathComponent,
            audioDurationSec: meta.duration,
            aligner: "rolling-parakeet",
            chapters: meta.chapters,
            words: []
        )
        self.alignmentIndex = AudiobookAlignmentIndex(words: [], documentWordCount: totalDocWords)
        self.syncSource = AudiobookAsrService.isEnabledInCurrentEnvironment ? .rollingLive : .audioOnly
        return true
    }

    func seekAndPlay(chapter: Int, segment: Int, utf16Offset: Int, play: Bool, rate: Double) {
        self.rate = TTSRateMapper.clampedMultiplier(rate)
        cancelRollingSync()

        // 1. Exact or interpolated lookup in pre-computed or cached alignment index.
        if let hit = alignmentIndex.audioTime(forChapter: chapter, segment: segment, utf16Offset: utf16Offset) {
            seekPlayer(to: hit.timeSec, play: play)
            if syncSource == .rollingLive, !hit.isExact {
                scheduleRollingSnapAndLookahead(
                    aroundAudioTime: hit.timeSec, targetChapter: chapter, targetSegment: segment,
                    targetOffset: utf16Offset, snapPlayer: true
                )
            } else if syncSource == .rollingLive, play {
                scheduleLookaheadIfNeeded(currentAudioTime: hit.timeSec, nearChapter: chapter, nearSegment: segment)
            }
            return
        }

        // 2. Coarse estimate via embedded `.m4b` chapters + text ratio, then rolling 30s snap (#3).
        let coarse = AudiobookTextAligner.coarseAudioTime(
            forChapter: chapter, segment: segment, utf16Offset: utf16Offset,
            in: chapters, audioChapters: audioChapters, totalAudioDuration: duration
        )
        seekPlayer(to: coarse, play: play)

        if syncSource == .rollingLive, AudiobookAsrService.isEnabledInCurrentEnvironment {
            scheduleRollingSnapAndLookahead(
                aroundAudioTime: coarse, targetChapter: chapter, targetSegment: segment,
                targetOffset: utf16Offset, snapPlayer: play
            )
        }
    }

    func seekToAudioTime(_ seconds: TimeInterval, play: Bool) {
        let clamped = duration > 0 ? min(max(seconds, 0), duration) : max(0, seconds)
        cancelRollingSync()
        seekPlayer(to: clamped, play: play)
    }

    func play(rate: Double) {
        self.rate = TTSRateMapper.clampedMultiplier(rate)
        guard let player else { return }
        isPlaying = true
        if var pending = pendingSeek {
            pending.play = true
            pendingSeek = pending
            return
        }
        if inFlightSeekTarget == nil {
            player.playImmediately(atRate: Float(self.rate))
        }
    }

    func pause() {
        isPlaying = false
        if activeRollingIsSnap { cancelRollingSync() }
        if var pending = pendingSeek {
            pending.play = false
            pendingSeek = pending
        }
        player?.pause()
    }

    func setRate(_ newRate: Double) {
        self.rate = TTSRateMapper.clampedMultiplier(newRate)
        if isPlaying, pendingSeek == nil, inFlightSeekTarget == nil {
            player?.rate = Float(self.rate)
        }
    }

    func skip(bySeconds delta: TimeInterval, nearChapter: Int, nearSegment: Int) -> TimeInterval {
        let now = currentTime()
        let next = duration > 0 ? min(max(now + delta * rate, 0), duration) : max(0, now + delta * rate)
        if activeRollingIsSnap || !isTimeCovered(next) { cancelRollingSync() }
        seekPlayer(to: next, play: isPlaying)
        if syncSource == .rollingLive, isPlaying, !isTimeCovered(next) {
            let inferredCh = inferredDocumentChapter(atAudioTime: next) ?? nearChapter
            scheduleLookaheadIfNeeded(currentAudioTime: next, nearChapter: inferredCh, nearSegment: nearSegment)
        }
        return next
    }

    func seek(toFraction fraction: Double, chapterIndex: Int, nearSegment: Int) -> TimeInterval {
        let clamped = fraction.isNaN ? 0 : min(max(fraction, 0), 1)
        let range = fastChapterTimeRange(forChapter: chapterIndex)
        let target = range.start + clamped * max(0, range.end - range.start)
        if activeRollingIsSnap || !isTimeCovered(target) { cancelRollingSync() }
        seekPlayer(to: target, play: isPlaying)
        if syncSource == .rollingLive, isPlaying {
            let estSeg = chapters.indices.contains(chapterIndex)
                ? Int(clamped * Double(max(0, chapters[chapterIndex].segments.count - 1)))
                : nearSegment
            scheduleLookaheadIfNeeded(currentAudioTime: target, nearChapter: chapterIndex, nearSegment: estSeg)
        }
        return target
    }

    func cancelRollingSync() {
        let hadTask = rollingTask != nil
        rollingGeneration &+= 1
        rollingTask?.cancel()
        rollingTask = nil
        activeRollingIsSnap = false
        if hadTask { onStatusDetailChange?(nil) }
    }

    func stop() {
        sessionGeneration &+= 1
        seekGeneration &+= 1
        cancelRollingSync()
        cacheSaveTask?.cancel()
        cacheSaveTask = nil
        pendingSeek = nil
        inFlightSeekTarget = nil
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver); self.endObserver = nil }
        if let failObserver { NotificationCenter.default.removeObserver(failObserver); self.failObserver = nil }
        player?.pause()
        player = nil
        playerItem = nil
        isPlaying = false
        media = nil
        duration = 0
        chapters = []
        audioChapters = []
        matchedChapterMarkers = [:]
        alignmentIndex = AudiobookAlignmentIndex(words: [])
        syncMap = nil
        coveredRanges = []
        syncSource = .audioOnly
    }

    func currentTime() -> TimeInterval {
        if let target = inFlightSeekTarget { return target }
        if let pending = pendingSeek { return pending.seconds }
        guard let player else { return 0 }
        let sec = CMTimeGetSeconds(player.currentTime())
        return sec.isFinite ? max(0, sec) : 0
    }

    func currentAlignedWord() -> AudiobookAlignedWord? {
        alignmentIndex.word(atAudioTime: currentTime())
    }

    func chapterElapsedAndDuration(forChapter chapterIndex: Int) -> (elapsed: TimeInterval, duration: TimeInterval) {
        let now = currentTime()
        let range = fastChapterTimeRange(forChapter: chapterIndex)
        let chapterDur = max(0, range.end - range.start)
        let elapsed = min(max(now - range.start, 0), chapterDur)
        return (elapsed, chapterDur)
    }

    func inferredDocumentChapter(atAudioTime time: TimeInterval) -> Int? {
        guard let marker = audioChapters.first(where: { time >= $0.startSec && time < $0.endSec }) else { return nil }
        return matchedChapterMarkers.first(where: { $0.value.index == marker.index })?.key
    }

    /// Triggers rolling alignment of the current or upcoming 30s window when playback enters or
    /// approaches an unaligned region (Path #3). Bounded to 1 active task at a time.
    func scheduleLookaheadIfNeeded(currentAudioTime: TimeInterval, nearChapter: Int, nearSegment: Int) {
        guard syncSource == .rollingLive,
              AudiobookAsrService.isEnabledInCurrentEnvironment,
              rollingTask == nil,
              Date() >= rollingCooldownUntil,
              duration > 2.0,
              currentAudioTime < duration - 2.0 else { return }

        let targetStart: Double?
        if !isTimeCovered(currentAudioTime) {
            targetStart = max(0, currentAudioTime - Self.windowOverlapSec)
        } else {
            let ahead = currentAudioTime + Self.lookaheadTriggerSec
            if ahead < duration - 2.0, !isTimeCovered(ahead) {
                targetStart = max(0, ahead - Self.windowOverlapSec)
            } else {
                targetStart = nil
            }
        }
        guard let startSec = targetStart else { return }
        let effectiveCh = inferredDocumentChapter(atAudioTime: startSec) ?? nearChapter
        scheduleRollingWindow(startSec: startSec, nearChapter: effectiveCh, nearSegment: nearSegment, snapTarget: nil)
    }

    // MARK: - Private

    private func fastChapterTimeRange(forChapter chapterIndex: Int) -> (start: Double, end: Double) {
        if let marker = matchedChapterMarkers[chapterIndex] {
            return alignmentIndex.chapterTimeRange(
                forChapter: chapterIndex, in: chapters, audioChapters: [marker], totalDuration: duration
            )
        }
        return alignmentIndex.chapterTimeRange(
            forChapter: chapterIndex, in: chapters, audioChapters: [], totalDuration: duration
        )
    }

    func seekPlayer(to seconds: TimeInterval, play: Bool) {
        guard let player, let item = playerItem else { return }
        let clamped = duration > 0 ? min(max(seconds, 0), duration) : max(0, seconds)
        isPlaying = play
        if item.status == .readyToPlay {
            pendingSeek = nil
            performSeek(to: clamped)
        } else if item.status == .failed {
            isPlaying = false
            onPlaybackFailed?(item.error?.localizedDescription ?? "Audiobook playback failed")
        } else {
            // Keep paused until `.readyToPlay` lands so audio never leaks from 0:00 before seeking.
            pendingSeek = (clamped, play)
            player.pause()
        }
    }

    private func performSeek(to seconds: TimeInterval) {
        guard let player else { return }
        let gen = sessionGeneration
        seekGeneration &+= 1
        let targetSeekGen = seekGeneration
        inFlightSeekTarget = seconds
        let cm = CMTime(seconds: max(0, seconds), preferredTimescale: 1000)
        player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self, self.sessionGeneration == gen, self.seekGeneration == targetSeekGen else { return }
                self.inFlightSeekTarget = nil
                guard finished else { return }
                if self.isPlaying {
                    self.player?.playImmediately(atRate: Float(self.rate))
                } else {
                    self.player?.pause()
                }
                self.onSeekCompleted?()
            }
        }
    }
}
