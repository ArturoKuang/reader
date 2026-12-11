import Foundation
import os
import ReaderCore
import ReaderKokoro

extension Notification.Name {
    /// Fired on the main queue whenever Kokoro's model readiness changes.
    static let kokoroStatusDidChange = Notification.Name("reader.kokoroStatusDidChange")
}

/// Readiness state of the on-device Kokoro-82M Core ML model.
enum KokoroModelStatus: Equatable, Sendable {
    case notDownloaded
    case cached
    case preparing(String)
    case ready
    case failed(String)

    var summaryText: String {
        switch self {
        case .notDownloaded: return "Downloads automatically on first Listen (~350 MB)"
        case .cached: return "Cached on disk — ready to load"
        case .preparing(let message): return message
        case .ready: return "Ready (Apple Neural Engine)"
        case .failed(let message): return "Error: \(message)"
        }
    }
}

/// Synthesized PCM audio clip with aligned word timings in raw buffer seconds.
struct KokoroSynthesizedClip: Sendable {
    let samples: [Float]
    let sampleRate: Int
    let speedPlan: KokoroSpeedPlan
    /// Ranges relative to the synthesized text.
    let timings: [KokoroWordTiming]
    /// Model frames before any trailing pause is trimmed.
    let acousticFrames: Int
    let usedFastVocoder: Bool
    /// True when the clip came from the `KokoroShortClipPadding` retry.
    let wasPadded: Bool

    var rawAudioDuration: TimeInterval {
        guard sampleRate > 0 else { return 0 }
        return Double(samples.count) / Double(sampleRate)
    }
}

/// Errors classified so `TTSEngine` can skip text that cannot be spoken
/// without aborting the entire playback session.
enum KokoroServiceError: LocalizedError {
    case unpronounceableText(String)
    /// The model could not be downloaded, loaded, or initialized.
    case modelUnavailable(String)
    /// The model is loaded but one clip failed synthesis.
    case synthesisFailed(String)

    var errorDescription: String? {
        switch self {
        case .unpronounceableText(let detail): return detail
        case .modelUnavailable(let detail): return detail
        case .synthesisFailed(let detail): return detail
        }
    }
}

/// Shared actor owning the single on-device `KokoroAneManager` (Core ML ANE-v3)
/// across all open Reader windows.
actor KokoroEngineService {
    static let shared = KokoroEngineService()
    private static let log = Logger(subsystem: "com.reader.Reader", category: "kokoro")

    nonisolated static var modelsDirectory: URL {
        switch AppEnvironment.current.tts {
        case .kokoro(let dir):
            // Read-only model directory in test mode: never attempt to create or modify it.
            return URL(fileURLWithPath: dir, isDirectory: true)
        case .systemOnly:
            return URL(fileURLWithPath: AppEnvironment.current.paths.support, isDirectory: true)
                .appendingPathComponent("KokoroModels", isDirectory: true)
        case .live:
            let url = URL(fileURLWithPath: AppEnvironment.current.ensureDirectory(AppEnvironment.current.paths.support), isDirectory: true)
                .appendingPathComponent("KokoroModels", isDirectory: true)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
    }

    /// True when the ANE-v3 compiled Core ML bundles (with `coremldata.bin`) exist on disk.
    nonisolated static func isModelCachedOnDisk() -> Bool {
        if AppEnvironment.current.tts == .systemOnly {
            return false
        }
        let v3Root = modelsDirectory.appendingPathComponent("kokoro-82m-coreml/ANE-v3", isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(
            at: v3Root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return false }
        var validBundles = 0
        for case let url as URL in enumerator {
            if url.pathExtension == "mlmodelc" {
                let dataFile = url.appendingPathComponent("coremldata.bin")
                if FileManager.default.fileExists(atPath: dataFile.path) {
                    validBundles += 1
                    if validBundles >= 12 { return true }
                }
                enumerator.skipDescendants()
            }
        }
        return false
    }

    private var manager: KokoroAneManager?
    private var initTask: Task<KokoroAneManager, Error>?
    private var status: KokoroModelStatus

    private let memoryPolicy = KokoroMemoryPolicy()
    /// `synthesize` calls that have not returned. The model is only released at zero.
    private var inFlightSyntheses = 0
    private var synthesesSinceLoad = 0
    /// Serializes `KokoroAneManager` synthesis turns so temporary punctuation-pause
    /// padding on a short-clip retry can never bleed into a concurrent prefetch clip.
    private var synthesisTurnBusy = false
    private var synthesisTurnWaiters: [CheckedContinuation<Void, Never>] = []
    private var hasRecycled = false
    private var idleUnloadTask: Task<Void, Never>?

    init() {
        self.status = Self.isModelCachedOnDisk() ? .cached : .notDownloaded
    }

    func currentStatus() -> KokoroModelStatus {
        status
    }

    /// The process's physical footprint, the figure Activity Monitor shows as memory.
    /// Zero when the kernel does not report it.
    nonisolated static func currentPhysicalFootprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    /// (Re)starts the countdown after which an unused model is released.
    func scheduleIdleUnload() {
        idleUnloadTask?.cancel()
        let seconds = memoryPolicy.idleUnloadSeconds
        idleUnloadTask = Task {
            do {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            } catch {
                return
            }
            self.unloadIfIdle()
        }
    }

    /// Releases the model, and the Core ML caches it holds, when nothing is synthesizing.
    /// The next clip loads it again.
    func unloadIfIdle() {
        guard inFlightSyntheses == 0, manager != nil else { return }
        Self.log.notice("Unloading idle Kokoro model (footprint \(Self.currentPhysicalFootprintBytes()) bytes)")
        releaseManager()
    }

    private func recycleIfOverBudget() {
        guard manager != nil else { return }
        let footprint = Self.currentPhysicalFootprintBytes()
        guard memoryPolicy.shouldRecycle(
            footprintBytes: footprint,
            inFlightSyntheses: inFlightSyntheses,
            synthesesSinceLoad: synthesesSinceLoad,
            hasRecycledBefore: hasRecycled
        ) else { return }
        Self.log.notice(
            "Recycling Kokoro model: footprint \(footprint) bytes exceeds \(self.memoryPolicy.footprintBudgetBytes) after \(self.synthesesSinceLoad) syntheses"
        )
        hasRecycled = true
        releaseManager()
    }

    /// Callers must have checked that no synthesis is using the manager.
    private func releaseManager() {
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
        manager = nil
        synthesesSinceLoad = 0
        updateStatus(Self.isModelCachedOnDisk() ? .cached : .notDownloaded)
    }

    private func synthesisDidEnd() {
        inFlightSyntheses -= 1
        guard inFlightSyntheses == 0 else { return }
        recycleIfOverBudget()
        if manager != nil { scheduleIdleUnload() }
    }

    /// Quietly warms up Core ML models in the background only if already downloaded on disk.
    func prewarmIfCached(preferredVoiceID: String?) {
        guard AppEnvironment.current.tts != .systemOnly else { return }
        guard manager == nil, initTask == nil, Self.isModelCachedOnDisk() else { return }
        let voice = KokoroVoiceCatalog.resolve(preferredVoiceID).id
        Task {
            _ = try? await self.ensureReady(voiceID: voice)
        }
    }

    /// Downloads (if missing) and initializes the Kokoro-82M ANE-v3 pipeline.
    @discardableResult
    func ensureReady(voiceID: String) async throws -> KokoroAneManager {
        try Task.checkCancellation()
        switch AppEnvironment.current.tts {
        case .systemOnly:
            throw KokoroServiceError.modelUnavailable("Kokoro TTS is disabled in test mode.")
        case .kokoro:
            guard Self.isModelCachedOnDisk() else {
                throw KokoroServiceError.modelUnavailable("Kokoro models are not cached in READER_TEST_KOKORO_MODELS.")
            }
        case .live:
            break
        }
        let resolvedVoice = KokoroVoiceCatalog.resolve(voiceID).id
        if let manager {
            return manager
        }
        if let existing = initTask {
            let ready = try await existing.value
            try Task.checkCancellation()
            return ready
        }

        let cached = Self.isModelCachedOnDisk()
        updateStatus(.preparing(cached ? "Loading Kokoro voice…" : "Downloading Kokoro voice model…"))

        let directory = Self.modelsDirectory
        let task = Task<KokoroAneManager, Error> {
            let mgr = KokoroAneManager(
                variant: .english,
                defaultVoice: KokoroVoiceCatalog.defaultVoiceID,
                directory: directory,
                version: .v3
            )
            try await mgr.initialize(preloadVoices: [resolvedVoice])
            await mgr.setChunkPolicy(.packed)
            return mgr
        }
        initTask = task

        let result = await task.result
        initTask = nil

        switch result {
        case .success(let readyManager):
            manager = readyManager
            synthesesSinceLoad = 0
            updateStatus(.ready)
            // A prewarm with no clip after it must not hold the model forever.
            if inFlightSyntheses == 0 { scheduleIdleUnload() }
            try Task.checkCancellation()
            return readyManager
        case .failure(let error):
            if error is CancellationError {
                updateStatus(Self.isModelCachedOnDisk() ? .cached : .notDownloaded)
                throw CancellationError()
            }
            let message = error.localizedDescription
            updateStatus(.failed(message))
            throw KokoroServiceError.modelUnavailable(message)
        }
    }

    /// Synthesizes `spokenText` with Kokoro-82M and aligns its predicted durations back onto
    /// UTF-16 word ranges in `displayText`. `allowShortClipPadding` permits the silent-pause
    /// retry for ultra-short clips that fall below the fast vocoder's minimum frame count.
    func synthesize(
        displayText: String,
        spokenText: String,
        voiceID: String,
        rate: Double,
        allowShortClipPadding: Bool
    ) async throws -> KokoroSynthesizedClip {
        try Task.checkCancellation()
        inFlightSyntheses += 1
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
        defer { synthesisDidEnd() }
        let resolvedVoice = KokoroVoiceCatalog.resolve(voiceID).id
        let mgr = try await ensureReady(voiceID: resolvedVoice)
        try Task.checkCancellation()

        let effectiveSpoken = spokenText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? displayText
            : spokenText
        let speedPlan = KokoroSpeedPlan(rate: rate)
        await acquireSynthesisTurn()
        defer { releaseSynthesisTurn() }
        try Task.checkCancellation()

        // Failed attempts count too: they run the model on a new input shape.
        synthesesSinceLoad += 1
        let started = DispatchTime.now()
        let primaryFailure: String
        do {
            let result = try await mgr.synthesizeDetailed(
                text: effectiveSpoken,
                voice: resolvedVoice,
                speed: speedPlan.kokoroSpeed
            )
            try Task.checkCancellation()
            let clip = buildClip(
                from: result,
                displayText: displayText,
                spokenText: effectiveSpoken,
                speedPlan: speedPlan,
                wasPadded: false
            )
            logSynthesized(clip, textLength: displayText.utf16.count, since: started)
            return clip
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if let aneError = error as? KokoroAneError,
               case .inputProcessingFailed(let detail) = aneError {
                throw KokoroServiceError.unpronounceableText(detail)
            }
            try Task.checkCancellation()
            primaryFailure = error.localizedDescription
            guard allowShortClipPadding else {
                throw KokoroServiceError.synthesisFailed(primaryFailure)
            }
            Self.log.notice(
                "Primary synthesis failed at native speed \(speedPlan.kokoroSpeed); retrying with silent pause padding: \(primaryFailure, privacy: .public)"
            )
        }

        // Retry at the EXACT same native speed by stretching trailing silence to >=20 frames
        // so KokoroSourceGenerator accepts short clips without switching to time-stretching.
        synthesesSinceLoad += 1
        do {
            let basePhonemes = try await mgr.phonemes(for: effectiveSpoken)
            try Task.checkCancellation()
            guard let padPlan = KokoroShortClipPadding.plan(forPhonemes: basePhonemes) else {
                throw KokoroServiceError.synthesisFailed(primaryFailure)
            }
            await mgr.setPunctuationPauses([padPlan.pauseCharacter: .milliseconds(padPlan.pauseMilliseconds)])
            let paddedResult: KokoroAneSynthesisResult
            do {
                paddedResult = try await mgr.synthesizeFromPhonemesDetailed(
                    padPlan.phonemes,
                    voice: resolvedVoice,
                    speed: speedPlan.kokoroSpeed
                )
            } catch {
                await mgr.setPunctuationPauses([:])
                throw error
            }
            await mgr.setPunctuationPauses([:])
            try Task.checkCancellation()
            let clip = buildClip(
                from: paddedResult,
                displayText: displayText,
                spokenText: effectiveSpoken,
                speedPlan: speedPlan,
                wasPadded: true
            )
            logSynthesized(clip, textLength: displayText.utf16.count, since: started)
            return clip
        } catch is CancellationError {
            throw CancellationError()
        } catch let serviceError as KokoroServiceError {
            throw serviceError
        } catch {
            if let aneError = error as? KokoroAneError,
               case .inputProcessingFailed(let detail) = aneError {
                throw KokoroServiceError.unpronounceableText(detail)
            }
            let detail = error.localizedDescription
            Self.log.error("Padded synthesis failed: \(detail, privacy: .public)")
            throw KokoroServiceError.synthesisFailed(detail)
        }
    }

    private func buildClip(
        from result: KokoroAneSynthesisResult,
        displayText: String,
        spokenText: String,
        speedPlan: KokoroSpeedPlan,
        wasPadded: Bool
    ) -> KokoroSynthesizedClip {
        let rawTimings = KokoroWordAligner.align(
            sliceText: displayText,
            sliceUTF16Offset: 0,
            rawAudioDuration: result.durationSeconds,
            inputIds: result.inputIds,
            predictedDurations: result.predictedDurations,
            normalizedText: result.normalizedText ?? spokenText
        )
        let samples: [Float]
        let timings: [KokoroWordTiming]
        if wasPadded {
            samples = KokoroShortClipPadding.trimTrailingPause(
                samples: result.samples,
                sampleRate: result.sampleRate,
                inputIds: result.inputIds,
                predictedDurations: result.predictedDurations
            )
            let trimmedDuration = result.sampleRate > 0
                ? Double(samples.count) / Double(result.sampleRate)
                : 0
            timings = KokoroShortClipPadding.clampedTimings(rawTimings, toDuration: trimmedDuration)
        } else {
            samples = result.samples
            timings = rawTimings
        }
        // FluidAudio 0.18.5+ natively applies the 2/3 COLA correction to the ANE-v3 fast
        // generator so fast and base vocoder clips match at the reference level.
        return KokoroSynthesizedClip(
            samples: samples,
            sampleRate: result.sampleRate,
            speedPlan: speedPlan,
            timings: timings,
            acousticFrames: result.acousticFrames,
            usedFastVocoder: result.usedFastVocoder,
            wasPadded: wasPadded
        )
    }

    /// Metrics only. Document text never goes to the log.
    private func logSynthesized(_ clip: KokoroSynthesizedClip, textLength: Int, since started: DispatchTime) {
        let milliseconds = (DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000
        Self.log.notice(
            "Synthesized clip: utf16=\(textLength) frames=\(clip.acousticFrames) fastVocoder=\(clip.usedFastVocoder, privacy: .public) padded=\(clip.wasPadded, privacy: .public) synthMs=\(milliseconds) audioSec=\(clip.rawAudioDuration, format: .fixed(precision: 2))"
        )
    }

    private func acquireSynthesisTurn() async {
        if !synthesisTurnBusy {
            synthesisTurnBusy = true
            return
        }
        await withCheckedContinuation { continuation in
            synthesisTurnWaiters.append(continuation)
        }
    }

    private func releaseSynthesisTurn() {
        if synthesisTurnWaiters.isEmpty {
            synthesisTurnBusy = false
        } else {
            let next = synthesisTurnWaiters.removeFirst()
            next.resume()
        }
    }

    private func updateStatus(_ next: KokoroModelStatus) {
        guard status != next else { return }
        status = next
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .kokoroStatusDidChange, object: nil)
        }
    }
}
