import Foundation
import ReaderModels
import ReaderFormats

/// Estimates Kokoro acoustic frames from 1.0x base seconds, calibrated from observed clips.
public struct KokoroFrameBudget: Equatable, Sendable {
    /// 25 ms per frame.
    public static let framesPerSecond = 40.0
    public static let fastVocoderMaxFrames = 200
    public static let sourceGeneratorMinFrames = 20
    /// 20% margin under the fast-vocoder cap.
    public static let defaultOpeningMaxFrames = 160
    public static let defaultFramesPerBaseSecond = 40.0

    private static let smoothing = 0.3
    private static let ratioBounds = 20.0...80.0
    /// Shorter clips are mostly pause, so their ratio says little about speech.
    private static let minObservedBaseSeconds: TimeInterval = 0.5

    public var openingMaxFrames: Int
    /// Moving average of `acousticFrames × kokoroSpeed / baseSeconds`.
    public private(set) var framesPerBaseSecond: Double

    public init(
        openingMaxFrames: Int = defaultOpeningMaxFrames,
        framesPerBaseSecond: Double = defaultFramesPerBaseSecond
    ) {
        self.openingMaxFrames = openingMaxFrames
        self.framesPerBaseSecond = framesPerBaseSecond
    }

    /// `speed` is the native Kokoro speed (at most `KokoroSpeedPlan.maxNativeKokoroSpeed`), not the user's playback rate.
    public func estimatedFrames(baseSeconds: TimeInterval, speed: Float) -> Int {
        guard baseSeconds.isFinite, baseSeconds > 0, speed > 0 else { return 0 }
        return Int((baseSeconds * framesPerBaseSecond / Double(speed)).rounded(.up))
    }

    /// The inverse of `estimatedFrames`, before rounding.
    public func maxBaseSeconds(forFrames frames: Int, speed: Float) -> TimeInterval {
        Double(frames) * Double(speed) / framesPerBaseSecond
    }

    public mutating func observe(baseSeconds: TimeInterval, speed: Float, acousticFrames: Int) {
        guard baseSeconds.isFinite, baseSeconds >= Self.minObservedBaseSeconds,
              acousticFrames > 0, speed > 0 else { return }
        let observed = Double(acousticFrames) * Double(speed) / baseSeconds
        let ratio = min(max(observed, Self.ratioBounds.lowerBound), Self.ratioBounds.upperBound)
        framesPerBaseSecond += Self.smoothing * (ratio - framesPerBaseSecond)
    }
}
