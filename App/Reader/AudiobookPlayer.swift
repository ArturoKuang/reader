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

    /// Rolling window alignment state (bounded cardinality: at most 1 active + 1 lookahead task).
    private var rollingTask: Task<Void, Never>?
    private var alignedBuckets: Set<Int> = []
    private var sessionGeneration: UInt64 = 0
    private static let windowDurationSec: Double = 30.0
    private static let windowOverlapSec: Double = 3.0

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
        self.alignedBuckets = []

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
        self.localCachePath = Self.cachePath(forAudioPath: media.audioPath)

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
            for w in cachedMap.words {
                alignedBuckets.insert(Self.bucketIndex(for: w.startSec))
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
        if syncSource == .rollingLive, isPlaying {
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
            scheduleLookaheadIfNeeded(currentAudioTime: target, nearChapter: chapterIndex, nearSegment: nearSegment)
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

    /// Triggers rolling lookahead alignment of the upcoming 30s bucket when playback approaches
    /// an unaligned region (Path #3). Bounded to 1 active task at a time.
    func scheduleLookaheadIfNeeded(currentAudioTime: TimeInterval, nearChapter: Int, nearSegment: Int) {
        guard syncSource == .rollingLive,
              AudiobookAsrService.isEnabledInCurrentEnvironment,
              rollingTask == nil,
              duration > 0 else { return }

        let curBucket = Self.bucketIndex(for: currentAudioTime)
        let nextBucket = curBucket + 1
        let targetBucket: Int?
        if !alignedBuckets.contains(curBucket) {
            targetBucket = curBucket
        } else if !alignedBuckets.contains(nextBucket), Double(nextBucket) * Self.windowDurationSec < duration {
            targetBucket = nextBucket
        } else {
            targetBucket = nil
        }
        guard let bucket = targetBucket else { return }
        let startSec = max(0, Double(bucket) * Self.windowDurationSec - Self.windowOverlapSec)
        scheduleRollingWindow(
            bucket: bucket,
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

    private func scheduleRollingSnapAndLookahead(
        aroundAudioTime estimatedTime: TimeInterval,
        targetChapter: Int,
        targetSegment: Int,
        targetOffset: Int,
        snapPlayer: Bool
    ) {
        let bucket = Self.bucketIndex(for: estimatedTime)
        let startSec = max(0, estimatedTime - Self.windowDurationSec * 0.4)
        scheduleRollingWindow(
            bucket: bucket,
            startSec: startSec,
            nearChapter: targetChapter,
            nearSegment: targetSegment,
            snapTarget: snapPlayer ? (targetChapter, targetSegment, targetOffset) : nil
        )
    }

    private func scheduleRollingWindow(
        bucket: Int,
        startSec: Double,
        nearChapter: Int,
        nearSegment: Int,
        snapTarget: (chapter: Int, segment: Int, offset: Int)?
    ) {
        guard let media else { return }
        let gen = sessionGeneration
        let audioURL = URL(fileURLWithPath: media.audioPath)
        let sliceLen = min(Self.windowDurationSec + Self.windowOverlapSec, max(1, duration - startSec))
        guard sliceLen >= 1 else { return }

        rollingTask?.cancel()
        rollingTask = Task { [weak self] in
            guard let self else { return }
            do {
                let pcm = try await AudiobookMediaReader.extractMono16kPCM(
                    url: audioURL, startSec: startSec, durationSec: sliceLen
                )
                guard !Task.isCancelled else { return }
                let timedWords = try await AudiobookAsrService.shared.transcribeSlice(
                    samples16kHz: pcm,
                    offsetSec: startSec,
                    onStatus: { [weak self] msg in
                        Task { @MainActor [weak self] in
                            guard let self, self.sessionGeneration == gen else { return }
                            self.onStatusDetailChange?(msg)
                        }
                    }
                )
                guard !Task.isCancelled else { return }
                let endSec = startSec + sliceLen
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
                    self.alignedBuckets.insert(bucket)

                    if windowResult.matchRatio >= 0.30, !windowResult.alignedWords.isEmpty {
                        self.alignmentIndex = self.alignmentIndex.merging(
                            windowAlignedWords: windowResult.alignedWords,
                            windowStartSec: startSec,
                            windowEndSec: endSec,
                            documentWordCount: self.totalDocWords
                        )
                        if let currentMap = self.syncMap {
                            let updatedMap = currentMap.mergingWindow(
                                words: timedWords, startSec: startSec, endSec: endSec
                            )
                            self.syncMap = updatedMap
                            self.persistLocalCache(updatedMap)
                        }
                        if let snap = snapTarget,
                           let exact = self.alignmentIndex.audioTime(
                               forChapter: snap.chapter, segment: snap.segment, utf16Offset: snap.offset
                           ),
                           exact.isExact,
                           abs(exact.timeSec - self.currentTime()) > 1.2 {
                            self.seekPlayer(to: exact.timeSec, play: self.isPlaying)
                        }
                    }
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.sessionGeneration == gen else { return }
                    self.rollingTask = nil
                    self.onStatusDetailChange?(nil)
                    self.alignedBuckets.insert(bucket)
                }
            }
        }
    }

    private func persistLocalCache(_ map: AudiobookSyncMap) {
        guard let cachePath = localCachePath else { return }
        let fs = AppEnvironment.current.fs
        Task.detached(priority: .background) {
            try? map.save(to: cachePath, fs: fs)
        }
    }

    private static func bucketIndex(for seconds: Double) -> Int {
        max(0, Int(floor(seconds / windowDurationSec)))
    }

    private static func cachePath(forAudioPath audioPath: String) -> String {
        let support = AppEnvironment.current.ensureDirectory(AppEnvironment.current.paths.support)
        let dir = Paths.join(support, "AudiobookSync")
        let size = (try? FileManager.default.attributesOfItem(atPath: audioPath)[.size] as? NSNumber)?.int64Value ?? 0
        let digest = SHA256.hash(data: Data("\(audioPath)|\(size)".utf8))
        let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return Paths.join(dir, "\(hex).sync.json")
    }
}
