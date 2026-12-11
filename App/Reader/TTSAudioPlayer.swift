import AVFoundation
import Foundation
import ReaderCore

/// Owns the `AVAudioEngine` graph (`AVAudioPlayerNode` -> `AVAudioUnitTimePitch` -> mixer),
/// buffer scheduling, route-change invalidation, and latency-compensated playback clock.
@MainActor
final class TTSAudioPlayer {
    /// Trailing silence (in output seconds) appended when `AVAudioUnitTimePitch` is active.
    /// `AVAudioPlayerNode`'s completion callback fires ~100–204 ms before `AVAudioUnitTimePitch`
    /// finishes draining its internal overlap-add buffer; appending this silent tail prevents
    /// `stopBuffer()` from chopping off the end of the final word.
    static let timePitchDrainOutputSeconds: TimeInterval = 0.22
    /// Fallback latency used when `AVAudioUnitTimePitch.latency` reports `0.0` on macOS.
    static let fallbackTimePitchLatencySeconds: TimeInterval = 0.08

    var onConfigurationChange: (() -> Void)?

    private(set) var hasScheduledBuffer = false
    private(set) var isBufferPaused = false

    private let volume: Float
    private let audioEngine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private var audioGraphAttached = false
    private var configuredSampleRate: Int?
    private var configChangeObserver: NSObjectProtocol?
    private var playbackToken: UInt64 = 0

    init(volume: Float = 1) {
        self.volume = volume
        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: audioEngine,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.configuredSampleRate = nil
                self.onConfigurationChange?()
            }
        }
    }

    deinit {
        if let configChangeObserver { NotificationCenter.default.removeObserver(configChangeObserver) }
        playerNode.stop()
        audioEngine.stop()
    }

    func play(clip: KokoroSynthesizedClip, onBufferComplete: @escaping () -> Void) throws {
        let format = try ensureAudioGraph(sampleRate: clip.sampleRate)
        let drainSamples: Int
        if clip.speedPlan.needsTimePitch {
            drainSamples = Int(ceil(Self.timePitchDrainOutputSeconds * Double(clip.sampleRate) * Double(clip.speedPlan.timePitchRate)))
        } else {
            drainSamples = 0
        }
        let totalFrames = clip.samples.count + drainSamples
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(totalFrames)
        ) else {
            throw KokoroServiceError.synthesisFailed("Could not allocate audio buffer")
        }
        buffer.frameLength = AVAudioFrameCount(totalFrames)
        if let channel = buffer.floatChannelData?[0] {
            clip.samples.withUnsafeBufferPointer { source in
                if let base = source.baseAddress {
                    channel.update(from: base, count: source.count)
                }
            }
            if drainSamples > 0 {
                for index in clip.samples.count..<totalFrames {
                    channel[index] = 0
                }
            }
        }

        playbackToken &+= 1
        let token = playbackToken
        playerNode.stop()
        timePitch.reset()

        timePitch.pitch = 0
        timePitch.rate = clip.speedPlan.timePitchRate
        timePitch.bypass = !clip.speedPlan.needsTimePitch
        playerNode.volume = volume

        hasScheduledBuffer = true
        isBufferPaused = false

        playerNode.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, token == self.playbackToken else { return }
                    onBufferComplete()
                }
            }
        }
        playerNode.play()
    }

    func pause() {
        playerNode.pause()
        isBufferPaused = true
    }

    func resume() throws {
        if !audioEngine.isRunning { try audioEngine.start() }
        playerNode.play()
        isBufferPaused = false
    }

    func stopBuffer() {
        playbackToken &+= 1
        playerNode.stop()
        timePitch.reset()
        hasScheduledBuffer = false
        isBufferPaused = false
    }

    func markBufferFinishedWhilePaused() {
        hasScheduledBuffer = false
        isBufferPaused = false
    }

    func invalidateForRouteChange() {
        playbackToken &+= 1
        timePitch.reset()
        hasScheduledBuffer = false
        isBufferPaused = false
    }

    func stopEngine() {
        if audioEngine.isRunning { audioEngine.stop() }
    }

    /// Raw buffer seconds already heard by the user, compensated for output and time-pitch latency.
    func currentPlaybackTime() -> TimeInterval? {
        guard hasScheduledBuffer,
              let nodeTime = playerNode.lastRenderTime,
              nodeTime.isSampleTimeValid,
              let playerTime = playerNode.playerTime(forNodeTime: nodeTime),
              playerTime.isSampleTimeValid,
              playerTime.sampleRate > 0 else { return nil }
        let rawSec = Double(playerTime.sampleTime) / playerTime.sampleRate
        let outputLatency = max(0, audioEngine.outputNode.presentationLatency)
        let reportedPitchLatency = max(0, timePitch.latency)
        let pitchLatency = timePitch.bypass ? 0 : (reportedPitchLatency > 0 ? reportedPitchLatency : Self.fallbackTimePitchLatencySeconds)
        let rateScale = timePitch.bypass ? 1.0 : Double(timePitch.rate)
        return max(0, rawSec - (outputLatency + pitchLatency) * rateScale)
    }

    private func ensureAudioGraph(sampleRate: Int) throws -> AVAudioFormat {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 1) else {
            throw KokoroServiceError.synthesisFailed("Invalid audio sample rate \(sampleRate)")
        }
        if !audioGraphAttached {
            audioEngine.attach(playerNode)
            audioEngine.attach(timePitch)
            audioGraphAttached = true
        }
        if configuredSampleRate != sampleRate {
            if audioEngine.isRunning { audioEngine.stop() }
            audioEngine.disconnectNodeOutput(playerNode)
            audioEngine.disconnectNodeOutput(timePitch)
            audioEngine.connect(playerNode, to: timePitch, format: format)
            audioEngine.connect(timePitch, to: audioEngine.mainMixerNode, format: format)
            configuredSampleRate = sampleRate
            audioEngine.prepare()
        }
        if !audioEngine.isRunning {
            try audioEngine.start()
        }
        return format
    }
}
