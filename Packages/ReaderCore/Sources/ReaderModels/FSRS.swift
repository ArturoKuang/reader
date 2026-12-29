import Foundation

public enum ReviewItemKind: String, Codable, Equatable, Sendable {
    case note
    case word
}

public enum FSRSGrade: Int, Codable, CaseIterable, Equatable, Sendable, Identifiable {
    case forgot = 1
    case hard = 2
    case good = 3
    case easy = 4

    public var id: Int { rawValue }

    public var label: String {
        switch self {
        case .forgot: return "Forgot"
        case .hard: return "Hard"
        case .good: return "Good"
        case .easy: return "Easy"
        }
    }
}

public enum ReviewConfidence: String, Codable, CaseIterable, Equatable, Sendable, Identifiable {
    case none = ""
    case sure = "Sure"
    case shaky = "Shaky"
    case blank = "Blank"

    public var id: String { rawValue }

    public static let selectableCases: [ReviewConfidence] = [.sure, .shaky, .blank]
}

public struct FSRSCard: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var itemKind: ReviewItemKind
    public var stability: Double
    public var difficulty: Double
    public var retrievability: Double
    public var lastReviewedAt: TimeInterval
    public var dueAt: TimeInterval
    public var retry: Bool
    public var turn: Int
    public var lastGrade: FSRSGrade?
    public var lastConfidence: ReviewConfidence

    public init(
        id: String,
        itemKind: ReviewItemKind,
        stability: Double,
        difficulty: Double,
        retrievability: Double,
        lastReviewedAt: TimeInterval,
        dueAt: TimeInterval,
        retry: Bool,
        turn: Int,
        lastGrade: FSRSGrade? = nil,
        lastConfidence: ReviewConfidence = .none
    ) {
        self.id = id
        self.itemKind = itemKind
        self.stability = stability
        self.difficulty = difficulty
        self.retrievability = retrievability
        self.lastReviewedAt = lastReviewedAt
        self.dueAt = dueAt
        self.retry = retry
        self.turn = turn
        self.lastGrade = lastGrade
        self.lastConfidence = lastConfidence
    }

    public static func initial(
        id: String,
        itemKind: ReviewItemKind,
        now: TimeInterval,
        initialDays: Int = 3
    ) -> FSRSCard {
        FSRSCard(
            id: id,
            itemKind: itemKind,
            stability: 3.17,
            difficulty: 5.28,
            retrievability: 1.0,
            lastReviewedAt: now,
            dueAt: now + Double(initialDays) * FSRSScheduler.daySeconds,
            retry: false,
            turn: 0,
            lastGrade: nil,
            lastConfidence: .none
        )
    }

    private static func roundMetric(_ value: Double, scale: Double = 1_000_000) -> Double {
        (value * scale).rounded() / scale
    }

    /// A Markdown comment stores numbers with 12 significant digits. At current
    /// dates the same timestamp can differ by a few milliseconds in learning.json.
    public func matchesReview(_ other: FSRSCard) -> Bool {
        self == other || (id == other.id && toJSONValue().compactJSON() == other.toJSONValue().compactJSON())
    }

    public func isDue(at now: TimeInterval) -> Bool {
        if dueAt <= now { return true }
        // An immediate retry is dated at the millisecond the answer was graded.
        // Compare the clock at that same precision, even on a fast reload.
        return retry && dueAt == lastReviewedAt && dueAt <= Self.roundMetric(now, scale: 1_000)
    }

    public func toJSONValue() -> JSONValue {
        var object: [String: JSONValue] = [
            "kind": .string(itemKind.rawValue),
            "stability": .number(Self.roundMetric(stability)),
            "difficulty": .number(Self.roundMetric(difficulty)),
            "retrievability": .number(Self.roundMetric(retrievability)),
            "last": .number(Self.roundMetric(lastReviewedAt, scale: 1_000)),
            "due": .number(Self.roundMetric(dueAt, scale: 1_000)),
            "retry": .bool(retry),
            "turn": .number(Double(turn)),
        ]
        if let lastGrade {
            object["grade"] = .number(Double(lastGrade.rawValue))
        }
        if lastConfidence != .none {
            object["confidence"] = .string(lastConfidence.rawValue)
        }
        return .object(object)
    }

    public static func fromJSONValue(_ value: JSONValue, id: String, itemKind: ReviewItemKind) -> FSRSCard? {
        guard let object = value.object,
              let stability = object["stability"]?.double,
              let difficulty = object["difficulty"]?.double,
              let last = object["last"]?.double,
              let due = object["due"]?.double,
              let turn = object["turn"]?.int else {
            return nil
        }
        let resolvedKind = object["kind"]?.string.flatMap(ReviewItemKind.init(rawValue:)) ?? itemKind
        let retrievability = object["retrievability"]?.double ?? 1.0
        let retry = object["retry"]?.bool ?? false
        let grade = object["grade"]?.int.flatMap(FSRSGrade.init(rawValue:))
        let confidence = object["confidence"]?.string.flatMap(ReviewConfidence.init(rawValue:)) ?? .none
        return FSRSCard(
            id: id,
            itemKind: resolvedKind,
            stability: stability,
            difficulty: difficulty,
            retrievability: retrievability,
            lastReviewedAt: last,
            dueAt: due,
            retry: retry,
            turn: turn,
            lastGrade: grade,
            lastConfidence: confidence
        )
    }
}

/// FSRS-6 DSR scheduler matching `docs/redesign/final/review.js`.
/// Reference: https://github.com/open-spaced-repetition/awesome-fsrs/wiki/The-Algorithm#fsrs-6
public enum FSRSScheduler {
    public static let decay: Double = 0.1542
    public static let factor: Double = pow(0.9, -1.0 / decay) - 1.0
    public static let daySeconds: TimeInterval = 86_400

    public static func bounded(_ value: Double, min lower: Double, max upper: Double) -> Double {
        Swift.min(upper, Swift.max(lower, value))
    }

    public static func recallProbability(elapsedDays: Double, stability: Double) -> Double {
        let safeDays = Swift.max(0.0, elapsedDays)
        let safeStability = Swift.max(0.01, stability)
        return pow(1.0 + factor * (safeDays / safeStability), -decay)
    }

    public static func elapsedDays(for card: FSRSCard, now: TimeInterval) -> Double {
        Swift.max(0.0, (now - card.lastReviewedAt) / daySeconds)
    }

    public static func schedule(
        _ card: FSRSCard,
        grade: FSRSGrade,
        now: TimeInterval,
        confidence: ReviewConfidence = .none
    ) -> FSRSCard {
        let s = Swift.max(0.01, card.stability)
        let d = card.difficulty
        let days = elapsedDays(for: card, now: now)
        let r = recallProbability(elapsedDays: days, stability: s)
        let delta = -3.0194 * Double(grade.rawValue - 3) * (10.0 - d) / 9.0
        let difficulty = bounded(
            0.999 * (d + delta) + 0.001 * (6.4133 - exp(0.8334 * 3.0) + 1.0),
            min: 1.0,
            max: 10.0
        )
        var stability: Double
        if days < 1.0 {
            let gain = exp(0.5425 * (Double(grade.rawValue - 3) + 0.0912)) * pow(s, -0.0658)
            stability = s * (grade == .forgot ? gain : Swift.max(1.0, gain))
        } else if grade == .forgot {
            stability = Swift.min(
                s,
                1.4835 * pow(d, -0.0614) * (pow(s + 1.0, 0.2629) - 1.0) * exp((1.0 - r) * 1.6483)
            )
        } else {
            let multiplier: Double
            switch grade {
            case .hard: multiplier = 0.6014
            case .easy: multiplier = 1.8729
            default: multiplier = 1.0
            }
            stability = s * (1.0 + exp(1.8722) * (11.0 - d) * pow(s, -0.1666) * expm1((1.0 - r) * 0.796) * multiplier)
        }
        stability = bounded(stability, min: 0.01, max: 36_500.0)
        let roundedStability = (stability * 1_000_000).rounded() / 1_000_000
        let roundedDifficulty = (difficulty * 1_000_000).rounded() / 1_000_000
        let roundedNow = (now * 1_000).rounded() / 1_000
        let interval = Swift.max(1, Int(roundedStability.rounded()))
        var next = card
        next.stability = roundedStability
        next.difficulty = roundedDifficulty
        next.retrievability = 1.0
        next.lastReviewedAt = roundedNow
        next.lastGrade = grade
        next.lastConfidence = confidence
        next.dueAt = grade == .forgot ? roundedNow : roundedNow + Double(interval) * daySeconds
        next.retry = (grade == .forgot)
        next.turn = card.turn + 1
        return next
    }

    public static func dueCards(_ cards: [FSRSCard], now: TimeInterval) -> [FSRSCard] {
        cards
            .filter { $0.isDue(at: now) }
            .sorted { lhs, rhs in
                if lhs.retry != rhs.retry { return !lhs.retry && rhs.retry }
                if lhs.retry && rhs.retry { return lhs.lastReviewedAt < rhs.lastReviewedAt }
                if lhs.dueAt != rhs.dueAt { return lhs.dueAt < rhs.dueAt }
                return lhs.id < rhs.id
            }
    }

    public static func intervalLabel(for scheduled: FSRSCard) -> String {
        if scheduled.retry { return "This session" }
        let days = Swift.max(1, Int(((scheduled.dueAt - scheduled.lastReviewedAt) / daySeconds).rounded()))
        if days == 1 { return "Tomorrow" }
        if days > 59 { return "\(Int((Double(days) / 30.0).rounded())) months" }
        return "\(days) days"
    }

    public static func deferToTomorrow(_ card: FSRSCard, now: TimeInterval) -> FSRSCard {
        var next = card
        next.retry = false
        next.dueAt = now + daySeconds
        return next
    }
}
