import Foundation
import ReaderCore

/// Bounded lookahead synthesis cache (up to 4 clips) and in-flight prefetch driver for `TTSEngine`.
@MainActor
final class TTSPrefetchController {
    struct Key: Hashable, Sendable {
        let chapter: Int
        let segment: Int
        let offset: Int
        let voiceID: String
        let rateHundredths: Int

        init(chapter: Int, segment: Int, offset: Int, voiceID: String, rate: Double) {
            self.chapter = chapter
            self.segment = segment
            self.offset = offset
            self.voiceID = voiceID
            self.rateHundredths = Int((rate * 100).rounded())
        }
    }

    private static let maxCachedClips = 4

    private var generation: UInt64 = 0
    private var driverTask: Task<Void, Never>?
    private var activeKey: Key?
    private var activeTask: Task<KokoroSynthesizedClip, Error>?
    private var cache: [Key: KokoroSynthesizedClip] = [:]
    private var order: [Key] = []

    deinit {
        driverTask?.cancel()
        activeTask?.cancel()
    }

    func takeCached(for key: Key) -> KokoroSynthesizedClip? {
        guard let clip = cache.removeValue(forKey: key) else { return nil }
        order.removeAll { $0 == key }
        return clip
    }

    /// Joins an already-running prefetch for `key`, or cancels unrelated prefetch work.
    func joinOrCancelInFlight(for key: Key) -> Task<KokoroSynthesizedClip, Error>? {
        if activeKey == key, let inFlight = activeTask {
            activeKey = nil
            activeTask = nil
            return inFlight
        }
        cancelTasks()
        return nil
    }

    func cancelTasks() {
        generation &+= 1
        driverTask?.cancel()
        driverTask = nil
        activeTask?.cancel()
        activeTask = nil
        activeKey = nil
    }

    func clearAll() {
        cancelTasks()
        cache.removeAll()
        order.removeAll()
    }

    func scheduleLookahead(
        afterChapter chapter: Int,
        segment: Int,
        chapters: [TTSChapterPlan],
        voiceID: String,
        rate: Double,
        service: KokoroEngineService,
        isStillActive: @escaping @MainActor () -> Bool
    ) {
        let targets = TTSTextPlanner.lookaheadTargets(
            afterChapter: chapter,
            segment: segment,
            count: 2,
            in: chapters
        ).map { target in
            (
                target.chapter,
                target.segment,
                target.offset,
                target.text,
                Key(chapter: target.chapter, segment: target.segment, offset: target.offset, voiceID: voiceID, rate: rate)
            )
        }

        let desiredKeys = Set(targets.map(\.4))
        // Keep any in-flight prefetch if it matches one of our desired lookahead segments.
        let preservedKey: Key?
        let preservedTask: Task<KokoroSynthesizedClip, Error>?
        if let currentKey = activeKey, desiredKeys.contains(currentKey), let currentTask = activeTask {
            preservedKey = currentKey
            preservedTask = currentTask
            driverTask?.cancel()
            driverTask = nil
        } else {
            preservedKey = nil
            preservedTask = nil
            cancelTasks()
        }

        let pendingTargets = targets.filter { cache[$0.4] == nil }
        guard !pendingTargets.isEmpty else { return }

        generation &+= 1
        let prefetchGen = generation

        driverTask = Task { [weak self] in
            // Finish any preserved in-flight prefetch first so its work is stored and never wasted.
            if let preservedKey, let preservedTask {
                if let clip = try? await preservedTask.value, !Task.isCancelled {
                    await MainActor.run { [weak self] in
                        guard let self, self.generation == prefetchGen, isStillActive() else { return }
                        if self.activeKey == preservedKey {
                            self.activeKey = nil
                            self.activeTask = nil
                        }
                        self.store(clip, for: preservedKey)
                    }
                }
            }

            for (_, _, offset, text, key) in pendingTargets {
                guard !Task.isCancelled else { return }
                if key == preservedKey { continue }

                let alreadyCached = await MainActor.run { [weak self] () -> Bool in
                    guard let self, self.generation == prefetchGen, isStillActive() else { return true }
                    return self.cache[key] != nil
                }
                if alreadyCached { continue }

                let synthTask = Task<KokoroSynthesizedClip, Error> {
                    try await service.synthesize(
                        sliceText: text,
                        sliceUTF16Offset: offset,
                        voiceID: voiceID,
                        rate: rate
                    )
                }

                let registered = await MainActor.run { [weak self] () -> Bool in
                    guard let self, self.generation == prefetchGen, isStillActive() else { return false }
                    self.activeKey = key
                    self.activeTask = synthTask
                    return true
                }
                guard registered else {
                    synthTask.cancel()
                    return
                }

                do {
                    let clip = try await synthTask.value
                    guard !Task.isCancelled else { return }
                    await MainActor.run { [weak self] in
                        guard let self, self.generation == prefetchGen, isStillActive() else { return }
                        if self.activeKey == key {
                            self.activeKey = nil
                            self.activeTask = nil
                        }
                        self.store(clip, for: key)
                    }
                } catch {
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        if self.activeKey == key {
                            self.activeKey = nil
                            self.activeTask = nil
                        }
                    }
                    if Task.isCancelled { return }
                }
            }
        }
    }

    private func store(_ clip: KokoroSynthesizedClip, for key: Key) {
        if cache[key] == nil {
            order.append(key)
        }
        cache[key] = clip
        while order.count > Self.maxCachedClips {
            let evicted = order.removeFirst()
            cache.removeValue(forKey: evicted)
        }
    }
}
