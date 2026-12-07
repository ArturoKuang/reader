import Foundation
import ReaderModels
import ReaderFormats

/// When the on-device Kokoro model is released to give its Core ML and GPU caches back.
public struct KokoroMemoryPolicy: Equatable, Sendable {
    /// Process physical footprint above which the model is recycled between clips.
    public var footprintBudgetBytes: UInt64
    /// Footprint above which recycling no longer waits out the cooldown.
    public var hardLimitBytes: UInt64
    /// Cooldown between recycles, so a footprint that stays high after a release
    /// does not reload the model on every clip.
    public var minimumSynthesesBetweenRecycles: Int
    public var idleUnloadSeconds: TimeInterval

    public init(
        footprintBudgetBytes: UInt64 = 2_500_000_000,
        hardLimitBytes: UInt64 = 5_000_000_000,
        minimumSynthesesBetweenRecycles: Int = 10,
        idleUnloadSeconds: TimeInterval = 180
    ) {
        self.footprintBudgetBytes = footprintBudgetBytes
        self.hardLimitBytes = hardLimitBytes
        self.minimumSynthesesBetweenRecycles = minimumSynthesesBetweenRecycles
        self.idleUnloadSeconds = idleUnloadSeconds
    }

    public func shouldRecycle(
        footprintBytes: UInt64,
        inFlightSyntheses: Int,
        synthesesSinceLoad: Int,
        hasRecycledBefore: Bool
    ) -> Bool {
        // Never underneath a running call, and never a model that has not spoken yet.
        guard inFlightSyntheses == 0, synthesesSinceLoad > 0, footprintBytes > footprintBudgetBytes else { return false }
        return !hasRecycledBefore
            || footprintBytes > hardLimitBytes
            || synthesesSinceLoad >= minimumSynthesesBetweenRecycles
    }
}
