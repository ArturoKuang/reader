import AVFoundation
import CryptoKit
import Foundation
import os
import ReaderCore

/// Drives real audiobook playback (`AVPlayer`) with pre-computed `.sync.json` alignment (#1+#2)
/// and automatic rolling 30-second Parakeet window alignment fallback (#3).
@MainActor
final class AudiobookSessionController {
    private static let log = Logger(subsystem: "com.reader.Reader", category: "audiobook")

    enum SyncSource: Equatable {
        case precomputed
        case rollingLive
        case audioOnly
    }

    var onReachedEnd: (() -> Void)?
    var onStatusDetailChange: ((String?) -> Void)?
    var onPlaybackFailed: ((String) -> Void)?

    private(set) var media: AudiobookMedia?
    private(set) var duration: TimeInterval = 0
    private(set) var audioChapters: [AudiobookChapterMarker] = []
    private(set) var alignmentIndex = AudiobookAlignmentIndex(words: [])
    private(set) var syncSource: SyncSource = .audioOnly
    private(set) var isPlaying = false

    private let volume: Float
    private var rate: Double = 1.0
    private var player: AVPlayer?
    private var playerItem: AVPlayerItem?
    private var itemStatusObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var failObserver: NSObjectProtocol?
    private var pendingSeek: (seconds: TimeInterval, play: Bool)?
    private var chapters: [TTSChapterPlan] = []
    private var totalDocWords = 0
    private var syncMap: AudiobookSyncMap?
    private var localCachePath: String?

    /// Rolling window alignment state (bounded cardinality: at most 1 active task).
    private var rollingTask: Task<Void, Never>?
    private var coveredRanges: [(start: Double, end: Double)] = []
    private var rollingCooldownUntil: Date = .distantPast
    private var sessionGeneration: UInt64 = 0
    private static let windowDurationSec: Double = 30.0
    private static let windowOverlapSec: Double = 4.0
    private static let lookaheadTriggerSec: Double = 12.0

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
        guard sessionGeneration == gen else { return false }
        guard meta.isPlayable, meta.duration > 0 else {
            Self.log.error("Audiobook not playable: \(media.audioPath, privacy: .public) (playable=\(meta.isPlayable), duration=\(meta.duration))")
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
                        self.performSeek(to: pending.seconds, play: pending.play)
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
            }
            let built = await Task.detached(priority: .userInitiated) {
                AudiobookTextAligner.alignBook(syncMap: loaded, chapters: chapters)
            }.value
            guard sessionGeneration == gen else { return false }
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
            guard sessionGeneration == gen else { return false }
            self.alignmentIndex = built
            for w in built.words {
                recordCoveredRange(start: w.startSec, end: w.endSec + 1.0)
            }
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
        rollingTask?.cancel()
        rollingTask = nil
        onStatusDetailChange?(nil)

        // 1. Exact or interpolated lookup in pre-computed or cached alignment index.
        if let hit = alignmentIndex.audioTime(forChapter: chapter, segment: segment, utf16Offset: utf16Offset) {
            seekPlayer(to: hit.timeSec, play: play)
            if syncSource == .rollingLive, !hit.isExact {
                scheduleRollingSnapAndLookahead(
                    aroundAudioTime: hit.timeSec,
                    targetChapter: chapter,
                    targetSegment: segment,
                    targetOffset: utf16Offset,
                    snapPlayer: true
                )
            } else if syncSource == .rollingLive, play {
                scheduleLookaheadIfNeeded(currentAudioTime: hit.timeSec, nearChapter: chapter, nearSegment: segment)
            }
            return
        }

        // 2. Coarse estimate via embedded `.m4b` chapters + text ratio, then rolling 30s snap (#3).
        let coarse = AudiobookTextAligner.coarseAudioTime(
            forChapter: chapter,
            segment: segment,
            utf16Offset: utf16Offset,
            in: chapters,
            audioChapters: audioChapters,
            totalAudioDuration: duration
        )
        seekPlayer(to: coarse, play: play)

        if syncSource == .rollingLive, AudiobookAsrService.isEnabledInCurrentEnvironment {
            scheduleRollingSnapAndLookahead(
                aroundAudioTime: coarse,
                targetChapter: chapter,
                targetSegment: segment,
                targetOffset: utf16Offset,
                snapPlayer: play
            )
        }
    }

    func seekToAudioTime(_ seconds: TimeInterval, play: Bool) {
        let clamped = duration > 0 ? min(max(seconds, 0), duration) : max(0, seconds)
        seekPlayer(to: clamped, play: play)
    }

    func play(rate: Double) {
        self.rate = TTSRateMapper.clampedMultiplier(rate)
        guard let player else { return }
        isPlaying = true
        player.playImmediately(atRate: Float(self.rate))
    }

    func pause() {
        isPlaying = false
        player?.pause()
    }

    func setRate(_ newRate: Double) {
        self.rate = TTSRateMapper.clampedMultiplier(newRate)
        if isPlaying {
            player?.rate = Float(self.rate)
        }
    }

    func skip(bySeconds delta: TimeInterval, nearChapter: Int, nearSegment: Int) -> TimeInterval {
        let now = currentTime()
        let next = duration > 0 ? min(max(now + delta * rate, 0), duration) : max(0, now + delta * rate)
        seekPlayer(to: next, play: isPlaying)
        if syncSource == .rollingLive, isPlaying, !isTimeCovered(next) {
            rollingTask?.cancel()
            rollingTask = nil
            scheduleLookaheadIfNeeded(currentAudioTime: next, nearChapter: nearChapter, nearSegment: nearSegment)
        }
        return next
    }

    func seek(toFraction fraction: Double, chapterIndex: Int, nearSegment: Int) -> TimeInterval {
        let clamped = fraction.isNaN ? 0 : min(max(fraction, 0), 1)
        let range = alignmentIndex.chapterTimeRange(
            forChapter: chapterIndex,
            in: chapters,
            audioChapters: audioChapters,
            totalDuration: duration
        )
        let target = range.start + clamped * max(0, range.end - range.start)
        seekPlayer(to: target, play: isPlaying)
        if syncSource == .rollingLive, isPlaying {
            let estSeg = chapters.indices.contains(chapterIndex)
                ? Int(clamped * Double(max(0, chapters[chapterIndex].segments.count - 1)))
                : nearSegment
            if !isTimeCovered(target) {
                rollingTask?.cancel()
                rollingTask = nil
            }
            scheduleLookaheadIfNeeded(currentAudioTime: target, nearChapter: chapterIndex, nearSegment: estSeg)
        }
        return target
    }

    func stop() {
        sessionGeneration &+= 1
        rollingTask?.cancel()
        rollingTask = nil
        pendingSeek = nil
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let failObserver {
            NotificationCenter.default.removeObserver(failObserver)
            self.failObserver = nil
        }
        player?.pause()
        player = nil
        playerItem = nil
        isPlaying = false
        onStatusDetailChange?(nil)
    }

    func currentTime() -> TimeInterval {
        guard let player else { return 0 }
        let sec = CMTimeGetSeconds(player.currentTime())
        return sec.isFinite ? max(0, sec) : 0
    }

    func currentAlignedWord() -> AudiobookAlignedWord? {
        alignmentIndex.word(atAudioTime: currentTime())
    }

    func chapterElapsedAndDuration(forChapter chapterIndex: Int) -> (elapsed: TimeInterval, duration: TimeInterval) {
        let now = currentTime()
        if alignmentIndex.word(atAudioTime: now) == nil,
           let activeAudioChapter = audioChapters.first(where: { now >= $0.startSec && now < $0.endSec }) {
            return (max(0, now - activeAudioChapter.startSec), activeAudioChapter.durationSec)
        }
        let range = alignmentIndex.chapterTimeRange(
            forChapter: chapterIndex,
            in: chapters,
            audioChapters: audioChapters,
            totalDuration: duration
        )
        let chapterDur = max(0, range.end - range.start)
        let elapsed = min(max(now - range.start, 0), chapterDur)
        return (elapsed, chapterDur)
    }

    /// Triggers rolling alignment of the current or upcoming 30s window when playback enters or
    /// approaches an unaligned region (Path #3). Bounded to 1 active task at a time.
    func scheduleLookaheadIfNeeded(currentAudioTime: TimeInterval, nearChapter: Int, nearSegment: Int) {
        guard syncSource == .rollingLive,
              AudiobookAsrService.isEnabledInCurrentEnvironment,
              rollingTask == nil,
              Date() >= rollingCooldownUntil,
              duration > 0 else { return }

        let targetStart: Double?
        if !isTimeCovered(currentAudioTime) {
            targetStart = max(0, currentAudioTime - Self.windowOverlapSec)
        } else {
            let ahead = currentAudioTime + Self.lookaheadTriggerSec
            if ahead < duration, !isTimeCovered(ahead) {
                targetStart = max(0, ahead - Self.windowOverlapSec)
            } else {
                targetStart = nil
            }
        }
        guard let startSec = targetStart else { return }
        scheduleRollingWindow(
            startSec: startSec,
            nearChapter: nearChapter,
            nearSegment: nearSegment,
            snapTarget: nil
        )
    }

    // MARK: - Private

    private func seekPlayer(to seconds: TimeInterval, play: Bool) {
        guard let player, let item = playerItem else { return }
        let clamped = duration > 0 ? min(max(seconds, 0), duration) : max(0, seconds)
        isPlaying = play
        if item.status == .readyToPlay {
            pendingSeek = nil
            performSeek(to: clamped, play: play)
        } else if item.status == .failed {
            isPlaying = false
            onPlaybackFailed?(item.error?.localizedDescription ?? "Audiobook playback failed")
        } else {
            pendingSeek = (clamped, play)
            if play {
                player.playImmediately(atRate: Float(rate))
            } else {
                player.pause()
            }
        }
    }

    private func performSeek(to seconds: TimeInterval, play: Bool) {
        guard let player else { return }
        let gen = sessionGeneration
        let cm = CMTime(seconds: max(0, seconds), preferredTimescale: 1000)
        player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.sessionGeneration == gen else { return }
                if play && self.isPlaying {
                    self.player?.playImmediately(atRate: Float(self.rate))
                } else {
                    self.player?.pause()
                }
            }
        }
    }

    private struct SnapTarget {
        let chapter: Int
        let segment: Int
        let offset: Int
        let attemptsLeft: Int
    }

    private func scheduleRollingSnapAndLookahead(
        aroundAudioTime estimatedTime: TimeInterval,
        targetChapter: Int,
        targetSegment: Int,
        targetOffset: Int,
        snapPlayer: Bool,
        attemptsLeft: Int = 2
    ) {
        let startSec = max(0, estimatedTime - Self.windowDurationSec * 0.4)
        scheduleRollingWindow(
            startSec: startSec,
            nearChapter: targetChapter,
            nearSegment: targetSegment,
            snapTarget: snapPlayer
                ? SnapTarget(chapter: targetChapter, segment: targetSegment, offset: targetOffset, attemptsLeft: attemptsLeft)
                : nil
        )
    }

    private func scheduleRollingWindow(
        startSec: Double,
        nearChapter: Int,
        nearSegment: Int,
        snapTarget: SnapTarget?
    ) {
        guard let media else { return }
        let gen = sessionGeneration
        let audioURL = URL(fileURLWithPath: media.audioPath)
        let totalDur = duration

        rollingTask?.cancel()
        rollingTask = Task { [weak self] in
            guard let self else { return }
            do {
                let loadStart = Date()
                try await AudiobookAsrService.shared.ensureReady { [weak self] msg in
                    Task { @MainActor [weak self] in
                        guard let self, self.sessionGeneration == gen else { return }
                        self.onStatusDetailChange?(msg)
                    }
                }
                guard !Task.isCancelled else { return }

                // If model download/compilation took several seconds while audio kept playing,
                // align around the live playback position instead of a stale past window.
                let loadElapsed = Date().timeIntervalSince(loadStart)
                let (effectiveStart, effectiveSnap): (Double, SnapTarget?) = await MainActor.run {
                    if loadElapsed > 6.0 {
                        return (max(0, self.currentTime() - Self.windowOverlapSec), nil)
                    }
                    return (startSec, snapTarget)
                }
                let sliceLen = min(Self.windowDurationSec + Self.windowOverlapSec, max(1, totalDur - effectiveStart))
                guard sliceLen >= 1 else {
                    await MainActor.run { [weak self] in
                        guard let self, self.sessionGeneration == gen else { return }
                        self.rollingTask = nil
                        self.onStatusDetailChange?(nil)
                    }
                    return
                }

                let pcm = try await AudiobookMediaReader.extractMono16kPCM(
                    url: audioURL, startSec: effectiveStart, durationSec: sliceLen
                )
                guard !Task.isCancelled else { return }
                let timedWords = try await AudiobookAsrService.shared.transcribeSlice(
                    samples16kHz: pcm,
                    offsetSec: effectiveStart,
                    onStatus: nil
                )
                guard !Task.isCancelled else { return }
                let endSec = effectiveStart + sliceLen
                let chaptersSnapshot = await MainActor.run { self.chapters }
                let windowResult = await Task.detached(priority: .utility) {
                    AudiobookTextAligner.alignWindow(
                        windowWords: timedWords,
                        chapters: chaptersSnapshot,
                        nearChapter: nearChapter,
                        nearSegment: nearSegment
                    )
                }.value
                guard !Task.isCancelled else { return }

                await MainActor.run { [weak self] in
                    guard let self, self.sessionGeneration == gen else { return }
                    self.rollingTask = nil
                    self.onStatusDetailChange?(nil)
                    self.recordCoveredRange(start: effectiveStart, end: endSec)

                    if windowResult.matchRatio >= 0.30, !windowResult.alignedWords.isEmpty {
                        self.alignmentIndex = self.alignmentIndex.merging(
                            windowAlignedWords: windowResult.alignedWords,
                            windowStartSec: effectiveStart,
                            windowEndSec: endSec,
                            documentWordCount: self.totalDocWords
                        )
                        if let currentMap = self.syncMap {
                            let updatedMap = currentMap.mergingWindow(
                                words: timedWords, startSec: effectiveStart, endSec: endSec
                            )
                            self.syncMap = updatedMap
                            self.persistLocalCache(updatedMap)
                        }
                        if let snap = effectiveSnap {
                            self.applySnapConvergence(snap: snap, windowWords: windowResult.alignedWords)
                        }
                    } else {
                        Self.log.info("Audiobook rolling window [\(Int(effectiveStart))s-\(Int(endSec))s] low match ratio \(windowResult.matchRatio, format: .fixed(precision: 2)) (\(timedWords.count) ASR words)")
                    }
                }
            } catch {
                Self.log.error("Audiobook rolling alignment failed: \(error.localizedDescription, privacy: .public)")
                await MainActor.run { [weak self] in
                    guard let self, self.sessionGeneration == gen else { return }
                    self.rollingTask = nil
                    self.onStatusDetailChange?(nil)
                    self.rollingCooldownUntil = Date().addingTimeInterval(5.0)
                }
            }
        }
    }

    private func applySnapConvergence(snap: SnapTarget, windowWords: [AudiobookAlignedWord]) {
        if let exact = alignmentIndex.audioTime(
            forChapter: snap.chapter, segment: snap.segment, utf16Offset: snap.offset
        ), exact.isExact {
            if abs(exact.timeSec - currentTime()) > 1.2 { seekPlayer(to: exact.timeSec, play: isPlaying) }
            return
        }
        guard snap.attemptsLeft > 0,
              let projected = AudiobookAlignmentIndex.projectAudioTime(
                  forChapter: snap.chapter, segment: snap.segment, utf16Offset: snap.offset,
                  in: chapters, fromWindow: windowWords, totalDuration: duration
              ),
              abs(projected - currentTime()) > 3.0 else { return }
        seekPlayer(to: projected, play: isPlaying)
        scheduleRollingSnapAndLookahead(
            aroundAudioTime: projected, targetChapter: snap.chapter, targetSegment: snap.segment,
            targetOffset: snap.offset, snapPlayer: true, attemptsLeft: snap.attemptsLeft - 1
        )
    }

    private func isTimeCovered(_ sec: Double) -> Bool {
        coveredRanges.contains { sec >= $0.start && sec < $0.end - 1.5 }
    }

    private func recordCoveredRange(start: Double, end: Double) {
        guard end > start else { return }
        coveredRanges.append((start, end))
        coveredRanges.sort { $0.start < $1.start }
        var merged: [(start: Double, end: Double)] = []
        for range in coveredRanges {
            if let last = merged.last, range.start <= last.end + 0.5 {
                merged[merged.count - 1].end = max(last.end, range.end)
            } else {
                merged.append(range)
            }
        }
        coveredRanges = merged
    }

    private func persistLocalCache(_ map: AudiobookSyncMap) {
        guard let cachePath = localCachePath else { return }
        let fs = AppEnvironment.current.fs
        Task.detached(priority: .background) { try? map.save(to: cachePath, fs: fs) }
    }
}
