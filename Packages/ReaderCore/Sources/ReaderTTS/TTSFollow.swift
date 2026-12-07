import Foundation
import ReaderModels
import ReaderFormats

/// What one repaint of the spoken highlight may do to the scroll position.
public enum TTSScrollIntent: String, Equatable, Sendable, CaseIterable {
    /// Paint only. The view stays exactly where the reader left it.
    case none
    /// Playback advanced: keep each new spoken line aligned to eye level.
    case follow
    /// The reader asked to see this position.
    case recenter
}

/// Why the highlight is being painted.
public enum TTSRepaintCause: Equatable, Sendable, CaseIterable {
    /// The voice reached the next word or segment, or resumed.
    case advance
    /// A read-from-here, skip, or scrubber seek.
    case jump
    /// A speed, voice, or audio route restart.
    case repaint

    public func scrollIntent(isPlaying: Bool, followEnabled: Bool) -> TTSScrollIntent {
        switch self {
        case .jump: return .recenter
        case .advance, .repaint: return isPlaying && followEnabled ? .follow : .none
        }
    }
}

/// A scroll a document still owes the voice while the page that holds it loads.
public struct TTSPendingScroll: Equatable, Sendable {
    public var section: Int
    public var intent: TTSScrollIntent

    public init(section: Int, intent: TTSScrollIntent) {
        self.section = section
        self.intent = intent
    }

    /// Folds in a newer request. A repaint changes nothing, and a jump stays a jump
    /// when playback advances behind it.
    public func merging(section newSection: Int, intent newIntent: TTSScrollIntent) -> TTSPendingScroll {
        guard newIntent != .none else { return self }
        return TTSPendingScroll(section: newSection, intent: intent == .recenter ? .recenter : newIntent)
    }
}

/// A line of spoken text, identified independently of the scroll position.
public struct TTSFollowLine: Equatable, Sendable {
    /// Fraction of the combined heights within which two boxes overlap vertically enough
    /// to belong to the same visual line (absorbing tall/short glyphs and superscripts,
    /// while still separating adjacent 1.0x-leading lines whose mids differ by >= 0.5*(h1+h2)).
    public static let sameLineOverlapFactor = 0.45

    /// Page or section index.
    public var container: Int
    /// The line's vertical middle and height in that container's own coordinates.
    public var mid: Double
    public var height: Double

    public init(container: Int, mid: Double, height: Double) {
        self.container = container
        self.mid = mid
        self.height = height
    }

    /// Word rects on one line differ a little in height and baseline, but still overlap vertically.
    public func isSameLine(as other: TTSFollowLine) -> Bool {
        container == other.container && abs(mid - other.mid) <= (height + other.height) * Self.sameLineOverlapFactor
    }
}

/// A vertical scroll position, measured downward from the top of the content.
public struct TTSScrollViewport: Equatable, Sendable {
    public var offsetY: Double
    public var height: Double
    public var maxOffsetY: Double
    /// Top chrome or content inset inside the viewport.
    public var topInset: Double
    /// Bottom obstruction inside the viewport (such as the floating Read Aloud pill).
    public var bottomInset: Double

    public init(
        offsetY: Double,
        height: Double,
        maxOffsetY: Double,
        topInset: Double = 0,
        bottomInset: Double = 0
    ) {
        self.offsetY = offsetY
        self.height = height
        self.maxOffsetY = maxOffsetY
        self.topInset = topInset
        self.bottomInset = bottomInset
    }

    /// Height of the unobstructed reading area inside the viewport.
    public var usableHeight: Double {
        let inset = max(topInset, 0) + max(bottomInset, 0)
        let usable = height - inset
        return usable > 0 ? usable : height
    }

    /// Distance from the top of the viewport to the ergonomic eye-level anchor.
    /// Places the spoken line at `fraction` of the unobstructed reading area while keeping
    /// tall blocks (such as display equations) from clipping above the top edge.
    public func eyeLevelY(
        fraction: Double = TTSFollowPlanner.eyeLevelFraction,
        lineHeight: Double = 0,
        minTopMargin: Double = TTSFollowPlanner.minTopMargin
    ) -> Double {
        let usable = usableHeight
        guard usable > 0 else { return 0 }
        let clampedTop = max(topInset, 0)
        let clampedBottom = max(bottomInset, 0)
        let baseTop = (height - clampedTop - clampedBottom) > 0 ? clampedTop : 0
        let raw = baseTop + usable * fraction
        let minMid = baseTop + minTopMargin + max(lineHeight, 0) * 0.5
        return max(raw, minMid)
    }
}

/// Maps a scroll view's own coordinates, flipped or not, onto `TTSScrollViewport`.
public struct TTSScrollAxis: Equatable, Sendable {
    public var originY: Double
    public var viewportHeight: Double
    /// The lowest and highest origins the scroll view accepts.
    public var minOriginY: Double
    public var maxOriginY: Double
    /// True when y grows downward.
    public var isFlipped: Bool
    public var topInset: Double
    public var bottomInset: Double

    public init(
        originY: Double,
        viewportHeight: Double,
        minOriginY: Double,
        maxOriginY: Double,
        isFlipped: Bool,
        topInset: Double = 0,
        bottomInset: Double = 0
    ) {
        self.originY = originY
        self.viewportHeight = viewportHeight
        self.minOriginY = minOriginY
        self.maxOriginY = maxOriginY
        self.isFlipped = isFlipped
        self.topInset = topInset
        self.bottomInset = bottomInset
    }

    public var viewport: TTSScrollViewport {
        TTSScrollViewport(
            offsetY: isFlipped ? originY - minOriginY : maxOriginY - originY,
            height: viewportHeight,
            maxOffsetY: max(maxOriginY - minOriginY, 0),
            topInset: topInset,
            bottomInset: bottomInset
        )
    }

    /// Distance from the top of the content to a point in the scroll view's coordinates.
    public func contentY(_ y: Double) -> Double {
        isFlipped ? y - minOriginY : maxOriginY + viewportHeight - y
    }

    public func originY(forOffset offset: Double) -> Double {
        isFlipped ? minOriginY + offset : maxOriginY - offset
    }
}

/// Decides when follow-text scrolls, and where to. `WebTTSScript` mirrors this in the page.
///
/// Uses eye-level typewriter line tracking: words on the same line never move the page
/// (keeping fixations static), and each new line glides smoothly to the upper-third
/// ergonomic gaze anchor (`eyeLevelFraction`) of the unobstructed reading area.
public struct TTSFollowPlanner: Equatable, Sendable {
    /// Ergonomic upper-third eye-level anchor inside the unobstructed reading area.
    /// Below the macOS window toolbar, 0.38 of the unobstructed pane lands near ~36% of
    /// total window height: natural downward gaze with recent context above and generous
    /// lookahead below.
    public static let eyeLevelFraction = 0.38
    /// Minimum clearance kept above a tall spoken block (such as display math).
    public static let minTopMargin = 16.0
    /// Smaller moves than this many points are not worth making.
    public static let settleTolerance = 1.5

    public private(set) var handledLine: TTSFollowLine?

    public init() {}

    public mutating func reset() {
        handledLine = nil
    }

    /// False when `plan` cannot scroll, so the caller need not turn a page either.
    public func wants(_ intent: TTSScrollIntent, line: TTSFollowLine) -> Bool {
        switch intent {
        case .none: return false
        case .follow: return !(handledLine?.isSameLine(as: line) ?? false)
        case .recenter: return true
        }
    }

    /// The offset that puts `lineMidY` (measured like `viewport.offsetY`) at eye level,
    /// or nil to leave the view alone.
    public mutating func plan(
        _ intent: TTSScrollIntent, line: TTSFollowLine, lineMidY: Double, viewport: TTSScrollViewport
    ) -> Double? {
        guard viewport.height > 0, wants(intent, line: line) else { return nil }
        handledLine = line
        let anchorY = viewport.eyeLevelY(
            fraction: Self.eyeLevelFraction,
            lineHeight: line.height,
            minTopMargin: Self.minTopMargin
        )
        let target = min(max(lineMidY - anchorY, 0), max(viewport.maxOffsetY, 0))
        return abs(target - viewport.offsetY) > Self.settleTolerance ? target : nil
    }
}

/// Analytical critically-damped spring (zeta = 1) for velocity-continuous, zero-overshoot
/// eye-level scrolling. Retargeting mid-glide preserves current velocity so rapid short lines
/// or fast playback blend into one fluid motion without stop-start stutter.
public struct TTSScrollSpring: Equatable, Sendable {
    /// Natural angular frequency (rad/s) for steady line-by-line follow glides.
    public static let followOmega = 11.5
    /// Slightly crisper angular frequency (rad/s) for explicit jumps and re-centers.
    public static let recenterOmega = 14.0
    /// Jumps longer than `max(viewportHeight * multiple, floor)` snap instead of blur-scrolling.
    public static let maxAnimatedViewportMultiple = 2.5
    public static let minAnimatedJumpFloor = 1600.0
    /// Settle thresholds once the spring is visually indistinguishable from the target.
    public static let positionTolerance = 0.35
    public static let velocityTolerance = 4.0
    /// Clamped step interval (seconds) so frame drops never cause discontinuous leaps.
    public static let minStepDT = 1.0 / 240.0
    public static let maxStepDT = 1.0 / 20.0

    public private(set) var position: Double = 0
    public private(set) var velocity: Double = 0
    public private(set) var target: Double = 0
    public private(set) var omega: Double = followOmega
    public private(set) var isActive = false

    public init() {}

    public static func omega(for intent: TTSScrollIntent) -> Double {
        intent == .recenter ? recenterOmega : followOmega
    }

    public static func shouldAnimate(from current: Double, to target: Double, viewportHeight: Double) -> Bool {
        let limit = max(viewportHeight * maxAnimatedViewportMultiple, minAnimatedJumpFloor)
        return abs(target - current) <= limit
    }

    public mutating func start(from current: Double, to target: Double, omega: Double = followOmega) {
        self.position = current
        self.velocity = 0
        self.target = target
        self.omega = max(omega, 1.0)
        self.isActive = true
    }

    /// Updates the target in place while keeping current position and same-direction velocity continuous.
    public mutating func retarget(to target: Double, omega: Double = followOmega) {
        if velocity * (target - position) < 0 {
            velocity = 0
        }
        self.target = target
        self.omega = max(omega, 1.0)
        self.isActive = true
    }

    public mutating func stop() {
        velocity = 0
        isActive = false
    }

    /// Advances the spring by `rawDT` seconds using the exact closed-form critically-damped solution.
    @discardableResult
    public mutating func step(dt rawDT: Double) -> Double {
        guard isActive else { return position }
        let dt = min(max(rawDT, Self.minStepDT), Self.maxStepDT)
        let displacement = position - target
        let decay = exp(-omega * dt)
        let combined = velocity + omega * displacement
        let nextPosition = target + decay * (displacement + combined * dt)
        let nextVelocity = decay * (velocity - omega * combined * dt)
        if abs(nextPosition - target) <= Self.positionTolerance && abs(nextVelocity) <= Self.velocityTolerance {
            position = target
            velocity = 0
            isActive = false
        } else {
            position = nextPosition
            velocity = nextVelocity
        }
        return position
    }
}
