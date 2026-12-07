import AVFoundation
import CryptoKit
import Foundation
import os
import ReaderCore
import ReaderKokoro

/// Shared actor managing on-device Parakeet TDT ASR (via the already-linked `FluidAudio` package)
/// for rolling-window fallback alignment (#3) when a book has an audiobook without `.sync.json`.
actor AudiobookAsrService {
    static let shared = AudiobookAsrService()
    private static let log = Logger(subsystem: "com.reader.Reader", category: "audiobook-asr")
    private static let idleUnloadDelaySec: TimeInterval = 180

    nonisolated static var modelsDirectory: URL {
        let support = AppEnvironment.current.ensureDirectory(AppEnvironment.current.paths.support)
        let url = URL(fileURLWithPath: support, isDirectory: true)
            .appendingPathComponent("ParakeetModels", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    nonisolated static var isEnabledInCurrentEnvironment: Bool {
        // Never hit the network or download CoreML weights during automated test runs.
        AppEnvironment.current.tts != .systemOnly
    }

    nonisolated static func isModelCachedOnDisk() -> Bool {
        guard isEnabledInCurrentEnvironment else { return false }
        return AsrModels.modelsExist(at: modelsDirectory, version: .v3)
    }

    private var manager: AsrManager?
    private var loadTask: Task<AsrManager, Error>?
    private var loadStatusMessage: String?
    private var idleTask: Task<Void, Never>?
    private var inFlight = 0

    /// Ensures the Parakeet CoreML models are downloaded and loaded before extracting audio slices.
    func ensureReady(onStatus: (@Sendable (String) -> Void)? = nil) async throws {
        guard Self.isEnabledInCurrentEnvironment else { return }
        idleTask?.cancel()
        idleTask = nil
        _ = try await ensureManager(onStatus: onStatus)
        if inFlight == 0 {
            scheduleIdleUnload()
        }
    }

    func transcribeSlice(
        samples16kHz: [Float],
        offsetSec: Double,
        onStatus: (@Sendable (String) -> Void)? = nil
    ) async throws -> [AudiobookTimedWord] {
        guard Self.isEnabledInCurrentEnvironment else { return [] }
        guard !samples16kHz.isEmpty else { return [] }

        idleTask?.cancel()
        idleTask = nil
        inFlight += 1
        defer {
            inFlight -= 1
            if inFlight == 0 {
                scheduleIdleUnload()
            }
        }

        let asr = try await ensureManager(onStatus: onStatus)
        var decoderState = try TdtDecoderState(decoderLayers: await asr.decoderLayerCount)
        let result = try await asr.transcribe(samples16kHz, decoderState: &decoderState)
        guard let tokenTimings = result.tokenTimings, !tokenTimings.isEmpty else {
            return []
        }

        let wordTimings = buildWordTimings(from: tokenTimings)
        return wordTimings.map { wt in
            AudiobookTimedWord(
                word: wt.word,
                startSec: offsetSec + wt.startTime,
                endSec: offsetSec + wt.endTime,
                confidence: result.confidence
            )
        }
    }

    func scheduleIdleUnload() {
        idleTask?.cancel()
        idleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.idleUnloadDelaySec))
            guard !Task.isCancelled else { return }
            await self?.unloadIfIdle()
        }
    }

    private func unloadIfIdle() {
        guard inFlight == 0 else { return }
        manager = nil
        Self.log.info("Unloaded idle Parakeet ASR model")
    }

    private func ensureManager(onStatus: (@Sendable (String) -> Void)?) async throws -> AsrManager {
        if let manager { return manager }
        if let loadTask {
            if let loadStatusMessage { onStatus?(loadStatusMessage) }
            return try await loadTask.value
        }

        let dir = Self.modelsDirectory
        let cached = AsrModels.modelsExist(at: dir, version: .v3)
        let msg = cached ? "Loading speech sync model…" : "Downloading speech sync model…"
        loadStatusMessage = msg
        onStatus?(msg)

        let task = Task<AsrManager, Error> {
            let models = try await AsrModels.downloadAndLoad(to: dir, version: .v3)
            return AsrManager(config: .default, models: models)
        }
        loadTask = task
        do {
            let built = try await task.value
            manager = built
            loadTask = nil
            loadStatusMessage = nil
            return built
        } catch {
            loadTask = nil
            loadStatusMessage = nil
            Self.log.error("Parakeet ASR model load failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }
}

/// AVFoundation helpers for reading `.m4b`/`.mp3` duration, embedded chapters, and 16 kHz PCM slices.
enum AudiobookMediaReader {
    struct LoadedMetadata: Sendable {
        let isPlayable: Bool
        let duration: TimeInterval
        let chapters: [AudiobookChapterMarker]
    }

    static func loadMetadata(asset: AVURLAsset) async -> LoadedMetadata {
        let isPlayable = (try? await asset.load(.isPlayable)) ?? false
        let durationCM = (try? await asset.load(.duration)) ?? .zero
        let duration = durationCM.isNumeric ? max(0, CMTimeGetSeconds(durationCM)) : 0
        guard isPlayable, duration > 0 else {
            return LoadedMetadata(isPlayable: false, duration: 0, chapters: [])
        }

        var markers: [AudiobookChapterMarker] = []
        if let locales = try? await asset.load(.availableChapterLocales), let firstLocale = locales.first {
            if let groups = try? await asset.loadChapterMetadataGroups(withTitleLocale: firstLocale, containingItemsWithCommonKeys: [.commonKeyTitle]) {
                for (idx, group) in groups.enumerated() {
                    let start = CMTimeGetSeconds(group.timeRange.start)
                    let dur = CMTimeGetSeconds(group.timeRange.duration)
                    guard start.isFinite, dur.isFinite, dur > 0 else { continue }
                    let titleItem = AVMetadataItem.metadataItems(from: group.items, withKey: AVMetadataKey.commonKeyTitle, keySpace: .common).first
                    let title = (try? await titleItem?.load(.stringValue))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Chapter \(idx + 1)"
                    markers.append(
                        AudiobookChapterMarker(
                            index: idx,
                            title: title.isEmpty ? "Chapter \(idx + 1)" : title,
                            startSec: max(0, start),
                            endSec: max(0, start + dur)
                        )
                    )
                }
            }
        }
        return LoadedMetadata(isPlayable: true, duration: duration, chapters: markers)
    }

    /// Stable local cache path under `Application Support/Reader/AudiobookSync/` for rolling windows.
    static func syncCachePath(forAudioPath audioPath: String) -> String {
        let support = AppEnvironment.current.ensureDirectory(AppEnvironment.current.paths.support)
        let dir = Paths.join(support, "AudiobookSync")
        let size = (try? FileManager.default.attributesOfItem(atPath: audioPath)[.size] as? NSNumber)?.int64Value ?? 0
        let digest = SHA256.hash(data: Data("\(audioPath)|\(size)".utf8))
        let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return Paths.join(dir, "\(hex).sync.json")
    }

    /// Decodes a bounded `[startSec, startSec + durationSec]` audio slice directly to 16 kHz mono Float32 PCM
    /// for Parakeet rolling-window alignment (~30-50 ms per 30s window).
    static func extractMono16kPCM(url: URL, startSec: Double, durationSec: Double) async throws -> [Float] {
        let worker = Task.detached(priority: .utility) { () throws -> [Float] in
            let asset = AVURLAsset(url: url)
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            guard let track = tracks.first else { return [] }

            let reader = try AVAssetReader(asset: asset)
            let start = CMTime(seconds: max(0, startSec), preferredTimescale: 16_000)
            let span = CMTime(seconds: max(1, durationSec), preferredTimescale: 16_000)
            reader.timeRange = CMTimeRange(start: start, duration: span)

            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false,
            ]
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { return [] }
            reader.add(output)
            guard reader.startReading() else {
                throw reader.error ?? NSError(
                    domain: "AudiobookMediaReader", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Failed to start reading audiobook audio slice"]
                )
            }

            var samples: [Float] = []
            samples.reserveCapacity(Int(durationSec * 16_000))
            var scratch = Data()
            while reader.status == .reading, let sampleBuffer = output.copyNextSampleBuffer() {
                if Task.isCancelled {
                    reader.cancelReading()
                    throw CancellationError()
                }
                guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
                let totalBytes = CMBlockBufferGetDataLength(blockBuffer)
                let floatCount = totalBytes / MemoryLayout<Float>.size
                guard floatCount > 0 else { continue }
                let copyBytes = floatCount * MemoryLayout<Float>.size
                if scratch.count < copyBytes {
                    scratch.count = copyBytes
                }
                let copyStatus = scratch.withUnsafeMutableBytes { rawBuf -> OSStatus in
                    guard let base = rawBuf.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
                    return CMBlockBufferCopyDataBytes(
                        blockBuffer, atOffset: 0, dataLength: copyBytes, destination: base
                    )
                }
                guard copyStatus == kCMBlockBufferNoErr else { continue }
                scratch.withUnsafeBytes { rawBuf in
                    let typed = rawBuf.bindMemory(to: Float.self)
                    samples.append(contentsOf: typed.prefix(floatCount))
                }
            }
            if reader.status == .failed {
                throw reader.error ?? NSError(
                    domain: "AudiobookMediaReader", code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Failed decoding audiobook audio slice"]
                )
            }
            return samples
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }
}
