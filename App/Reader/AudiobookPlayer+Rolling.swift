import Foundation
import os
import ReaderCore

/// Rolling 30-second Parakeet window alignment, iterative snap convergence, and local cache
/// persistence for `AudiobookSessionController` (Fallback #3 when no `.sync.json` exists).
@MainActor
extension AudiobookSessionController {
    struct SnapTarget {
        let chapter: Int
        let segment: Int
        let offset: Int
        let attemptsLeft: Int
        let startedAt: Date
    }

    func scheduleRollingSnapAndLookahead(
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
                ? SnapTarget(
                    chapter: targetChapter, segment: targetSegment,
                    offset: targetOffset, attemptsLeft: attemptsLeft, startedAt: Date()
                )
                : nil
        )
    }

    func scheduleRollingWindow(
        startSec: Double,
        nearChapter: Int,
        nearSegment: Int,
        snapTarget: SnapTarget?
    ) {
        guard let media else { return }
        let gen = sessionGeneration
        rollingGeneration &+= 1
        let rGen = rollingGeneration
        activeRollingIsSnap = (snapTarget != nil)
        let audioURL = URL(fileURLWithPath: media.audioPath)
        let totalDur = duration

        rollingTask?.cancel()
        rollingTask = Task { [weak self] in
            do {
                let loadStart = Date()
                try await AudiobookAsrService.shared.ensureReady { [weak self] msg in
                    Task { @MainActor [weak self] in
                        guard let self, self.sessionGeneration == gen, self.rollingGeneration == rGen else { return }
                        self.onStatusDetailChange?(msg)
                    }
                }
                guard !Task.isCancelled else { return }

                let loadElapsed = Date().timeIntervalSince(loadStart)
                guard let (effectiveStart, effectiveSnap, effectiveCh, chaptersSnapshot) = await MainActor.run(body: { () -> (Double, SnapTarget?, Int, [TTSChapterPlan])? in
                    guard let self, self.sessionGeneration == gen, self.rollingGeneration == rGen else { return nil }
                    if loadElapsed > 6.0 {
                        let liveStart = max(0, self.currentTime() - Self.windowOverlapSec)
                        let liveCh = self.inferredDocumentChapter(atAudioTime: liveStart) ?? nearChapter
                        return (liveStart, nil, liveCh, self.chapters)
                    }
                    return (startSec, snapTarget, nearChapter, self.chapters)
                }) else { return }

                let sliceLen = min(Self.windowDurationSec + Self.windowOverlapSec, max(1, totalDur - effectiveStart))
                guard sliceLen >= 1 else {
                    await MainActor.run { [weak self] in
                        guard let self, self.sessionGeneration == gen, self.rollingGeneration == rGen else { return }
                        self.rollingTask = nil
                        self.activeRollingIsSnap = false
                        self.onStatusDetailChange?(nil)
                    }
                    return
                }

                let pcm = try await AudiobookMediaReader.extractMono16kPCM(
                    url: audioURL, startSec: effectiveStart, durationSec: sliceLen
                )
                guard !Task.isCancelled else { return }
                let timedWords = try await AudiobookAsrService.shared.transcribeSlice(
                    samples16kHz: pcm, offsetSec: effectiveStart, onStatus: nil
                )
                guard !Task.isCancelled else { return }
                let endSec = effectiveStart + sliceLen
                let windowResult = await Task.detached(priority: .utility) {
                    AudiobookTextAligner.alignWindow(
                        windowWords: timedWords, chapters: chaptersSnapshot,
                        nearChapter: effectiveCh, nearSegment: nearSegment
                    )
                }.value
                guard !Task.isCancelled else { return }

                await MainActor.run { [weak self] in
                    guard let self, self.sessionGeneration == gen, self.rollingGeneration == rGen else { return }
                    self.rollingTask = nil
                    self.activeRollingIsSnap = false
                    self.onStatusDetailChange?(nil)

                    if windowResult.matchRatio >= 0.30, !windowResult.alignedWords.isEmpty {
                        self.recordCoveredRange(start: effectiveStart, end: endSec)
                        self.alignmentIndex = self.alignmentIndex.merging(
                            windowAlignedWords: windowResult.alignedWords,
                            windowStartSec: effectiveStart, windowEndSec: endSec,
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
                        self.rollingCooldownUntil = Date().addingTimeInterval(4.0)
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                Self.log.error("Audiobook rolling alignment failed: \(error.localizedDescription, privacy: .public)")
                await MainActor.run { [weak self] in
                    guard let self, self.sessionGeneration == gen, self.rollingGeneration == rGen else { return }
                    self.rollingTask = nil
                    self.activeRollingIsSnap = false
                    self.onStatusDetailChange?(nil)
                    self.rollingCooldownUntil = Date().addingTimeInterval(5.0)
                }
            }
        }
    }

    func applySnapConvergence(snap: SnapTarget, windowWords: [AudiobookAlignedWord]) {
        if let exact = alignmentIndex.audioTime(
            forChapter: snap.chapter, segment: snap.segment, utf16Offset: snap.offset
        ), exact.isExact {
            let elapsedSinceClick = isPlaying ? max(0, Date().timeIntervalSince(snap.startedAt)) * rate : 0
            let expectedNow = exact.timeSec + elapsedSinceClick
            if abs(expectedNow - currentTime()) > 1.5 {
                seekPlayer(to: exact.timeSec, play: isPlaying)
            }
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

    func isTimeCovered(_ sec: Double) -> Bool {
        coveredRanges.contains { sec >= $0.start && sec < $0.end - 1.5 }
    }

    func recordCoveredRange(start: Double, end: Double) {
        guard end > start else { return }
        coveredRanges.append((start, end))
        coveredRanges = Self.mergeRanges(coveredRanges)
    }

    static func mergeRanges(_ input: [(start: Double, end: Double)]) -> [(start: Double, end: Double)] {
        let sorted = input.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        var merged: [(start: Double, end: Double)] = []
        for range in sorted {
            if let last = merged.last, range.start <= last.end + 0.5 {
                merged[merged.count - 1].end = max(last.end, range.end)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    static func buildChapterMarkerCache(
        chapters: [TTSChapterPlan],
        audioChapters: [AudiobookChapterMarker]
    ) -> [Int: AudiobookChapterMarker] {
        guard !audioChapters.isEmpty else { return [:] }
        var map: [Int: AudiobookChapterMarker] = [:]
        for ch in chapters {
            if let marker = AudiobookTextAligner.matchAudioChapter(
                forDocumentChapter: ch.chapterIndex, in: chapters, audioChapters: audioChapters
            ) {
                map[ch.chapterIndex] = marker
            }
        }
        return map
    }

    func persistLocalCache(_ map: AudiobookSyncMap) {
        guard let cachePath = localCachePath else { return }
        let fs = AppEnvironment.current.fs
        let previous = cacheSaveTask
        cacheSaveTask = Task.detached(priority: .background) {
            await previous?.value
            guard !Task.isCancelled else { return }
            try? map.save(to: cachePath, fs: fs)
        }
    }
}
