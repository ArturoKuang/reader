import Foundation

/// What one repaint of the spoken highlight may do to the scroll position.
public enum TTSScrollIntent: String, Equatable, Sendable, CaseIterable {
    /// Paint only. The view stays exactly where the reader left it.
    case none
    /// Playback advanced: keep the spoken line near the middle, scrolling as little as possible.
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

    /// Word rects on one line differ a little in height and baseline.
    public func isSameLine(as other: TTSFollowLine) -> Bool {
        container == other.container && abs(mid - other.mid) <= max(height, other.height) * 0.5
    }
}

/// A vertical scroll position, measured downward from the top of the content.
public struct TTSScrollViewport: Equatable, Sendable {
    public var offsetY: Double
    public var height: Double
    public var maxOffsetY: Double

    public init(offsetY: Double, height: Double, maxOffsetY: Double) {
        self.offsetY = offsetY
        self.height = height
        self.maxOffsetY = maxOffsetY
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

    public init(originY: Double, viewportHeight: Double, minOriginY: Double, maxOriginY: Double, isFlipped: Bool) {
        self.originY = originY
        self.viewportHeight = viewportHeight
        self.minOriginY = minOriginY
        self.maxOriginY = maxOriginY
        self.isFlipped = isFlipped
    }

    public var viewport: TTSScrollViewport {
        TTSScrollViewport(
            offsetY: isFlipped ? originY - minOriginY : maxOriginY - originY,
            height: viewportHeight,
            maxOffsetY: max(maxOriginY - minOriginY, 0)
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
public struct TTSFollowPlanner: Equatable, Sendable {
    /// A followed line this close to the middle, as a fraction of the viewport height, stays put.
    public static let deadzoneFraction = 0.12
    /// Smaller moves than this many points are not worth making.
    public static let settleTolerance = 2.0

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

    /// The offset that puts `lineMidY` (measured like `viewport.offsetY`) in the middle,
    /// or nil to leave the view alone.
    public mutating func plan(
        _ intent: TTSScrollIntent, line: TTSFollowLine, lineMidY: Double, viewport: TTSScrollViewport
    ) -> Double? {
        guard viewport.height > 0, wants(intent, line: line) else { return nil }
        handledLine = line
        let fromCenter = lineMidY - (viewport.offsetY + viewport.height * 0.5)
        if intent == .follow, abs(fromCenter) <= viewport.height * Self.deadzoneFraction { return nil }
        let target = min(max(lineMidY - viewport.height * 0.5, 0), max(viewport.maxOffsetY, 0))
        return abs(target - viewport.offsetY) > Self.settleTolerance ? target : nil
    }
}
