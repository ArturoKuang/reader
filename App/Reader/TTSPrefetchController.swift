import AppKit
import Foundation
import ReaderCore

/// Main-actor helper preparing clean spoken text for Kokoro synthesis while preserving
/// display-text UTF-16 offsets for word highlighting.
@MainActor
enum TTSSpeechTextPreparation {
    private static let maxCacheEntries = 2_048
    private static var knownWordCache: [String: Bool] = [:]

    static func spokenText(for page: TTSSynthesisPage) -> String {
        let lookup: ((String) -> Bool)? = page.lineBreakHyphenOffsets.isEmpty ? nil : { isKnownEnglishWord($0) }
        return TTSSpeechTextSanitizer.sanitize(
            page.text,
            lineBreakHyphenOffsets: page.lineBreakHyphenOffsets,
            isKnownWord: lookup
        )
    }

    private static func isKnownEnglishWord(_ word: String) -> Bool {
        let key = word.lowercased()
        if let cached = knownWordCache[key] {
            return cached
        }
        let misspelled = NSSpellChecker.shared.checkSpelling(
            of: key,
            startingAt: 0,
            language: "en_US",
            wrap: false,
            inSpellDocumentWithTag: 0,
            wordCount: nil
        )
        let known = misspelled.location == NSNotFound
        if knownWordCache.count >= maxCacheEntries {
            knownWordCache.removeAll(keepingCapacity: true)
        }
        knownWordCache[key] = known
        return known
    }
}

/// Manages lookahead synthesis and bounded clip caching for upcoming TTS pages so
/// playback transitions remain gapless without blocking or wasting in-flight work.
@MainActor
final class TTSPrefetchController {
    struct Key: Hashable, Sendable {
        let page: TTSSynthesisPage.ID
        let voiceID: String
        let rateHundredths: Int

        init(page: TTSSynthesisPage, voiceID: String, rate: Double) {
            self.page = page.id
            self.voiceID = voiceID
            self.rateHundredths = Int((rate * 100).rounded())
        }
    }

    private struct Target: Sendable {
        let page: TTSSynthesisPage
        let key: Key
    }

    private static let maxCachedClips = 3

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

    /// Removes and returns a completed clip from the cache if present.
    func takeCached(for key: Key) -> KokoroSynthesizedClip? {
        guard let clip = cache.removeValue(forKey: key) else { return nil }
        order.removeAll { $0 == key }
        return clip
    }

    /// Claims an in-flight prefetch task matching `key` so the active synthesizer can await it.
    /// Any unrelated in-flight prefetch is cancelled so it cannot delay the active page.
    func takeInFlightTask(for key: Key) -> Task<KokoroSynthesizedClip, Error>? {
        if activeKey == key, let inFlight = activeTask {
            activeKey = nil
            activeTask = nil
            // Stop the driver so it can't start another prefetch; leave `inFlight` running.
            generation &+= 1
            driverTask?.cancel()
            driverTask = nil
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

    func clearCache() {
        cancelTasks()
        cache.removeAll()
        order.removeAll()
    }

    /// Synthesizes up to two steady-budget pages following `page` ahead of time.
    /// `onFailure` returns `true` to keep prefetching later targets, or `false` to stop this driver.
    func scheduleLookahead(
        after page: TTSSynthesisPage,
        chapters: [TTSChapterPlan],
        isolated: [Int: Set<Int>],
        voiceID: String,
        rate: Double,
        service: KokoroEngineService,
        isStillActive: @escaping @MainActor () -> Bool,
        onFailure: @escaping @MainActor (TTSSynthesisPage, Error) -> Bool
    ) {
        let targets = TTSTextPlanner.lookaheadPages(
            after: page,
            count: 2,
            budget: .steady,
            isolated: isolated,
            in: chapters
        ).map { planned in
            Target(page: planned, key: Key(page: planned, voiceID: voiceID, rate: rate))
        }

        // Keep any in-flight prefetch if it matches one of our desired lookahead pages.
        let preserved: (target: Target, task: Task<KokoroSynthesizedClip, Error>)?
        if let currentTask = activeTask, let target = targets.first(where: { $0.key == activeKey }) {
            preserved = (target, currentTask)
            driverTask?.cancel()
            driverTask = nil
        } else {
            preserved = nil
            cancelTasks()
        }

        let pendingTargets = targets.filter { cache[$0.key] == nil }
        guard !pendingTargets.isEmpty else { return }

        generation &+= 1
        let prefetchGen = generation

        driverTask = Task { [weak self] in
            // Finish any preserved in-flight prefetch first so its work is stored and never wasted.
            if let preserved {
                let result = await preserved.task.result
                guard !Task.isCancelled,
                      self?.completePrefetch(
                          result, for: preserved.target, generation: prefetchGen,
                          isStillActive: isStillActive, onFailure: onFailure
                      ) == true else { return }
            }

            for target in pendingTargets {
                guard !Task.isCancelled else { return }
                if target.key == preserved?.target.key { continue }

                let alreadyCached = await MainActor.run { [weak self] () -> Bool in
                    guard let self, self.generation == prefetchGen, isStillActive() else { return true }
                    return self.cache[target.key] != nil
                }
                if alreadyCached { continue }

                let spokenText = await MainActor.run { TTSSpeechTextPreparation.spokenText(for: target.page) }
                let synthTask = Task<KokoroSynthesizedClip, Error> {
                    try await service.synthesize(
                        displayText: target.page.text,
                        spokenText: spokenText,
                        voiceID: voiceID,
                        rate: rate,
                        allowShortClipPadding: target.page.spans.count == 1
                    )
                }

                let registered = await MainActor.run { [weak self] () -> Bool in
                    guard let self, self.generation == prefetchGen, isStillActive() else { return false }
                    self.activeKey = target.key
                    self.activeTask = synthTask
                    return true
                }
                guard registered else {
                    synthTask.cancel()
                    return
                }

                let result = await synthTask.result
                guard !Task.isCancelled,
                      self?.completePrefetch(
                          result, for: target, generation: prefetchGen,
                          isStillActive: isStillActive, onFailure: onFailure
                      ) == true else { return }
            }
        }
    }

    /// Files a finished lookahead page. False means the driver that awaited it must stop.
    private func completePrefetch(
        _ result: Result<KokoroSynthesizedClip, Error>,
        for target: Target,
        generation gen: UInt64,
        isStillActive: @MainActor () -> Bool,
        onFailure: @MainActor (TTSSynthesisPage, Error) -> Bool
    ) -> Bool {
        guard generation == gen, isStillActive() else { return false }
        if activeKey == target.key {
            activeKey = nil
            activeTask = nil
        }
        switch result {
        case .success(let clip):
            store(clip, for: target.key)
            return true
        case .failure(let error):
            return onFailure(target.page, error)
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
