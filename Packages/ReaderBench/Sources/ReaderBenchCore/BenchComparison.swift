import Foundation

/// Distinguishes core benchmarks from end-to-end app timings (spec §7.8).
public enum MetricKind: String, Codable, Equatable, Sendable {
    case coreBench
    case appTiming
}

/// Dual-threshold limits from spec §7.8 and §9.
/// A metric fails ONLY when BOTH the relative limit and the minimum absolute change are crossed.
public struct ThresholdPolicy: Codable, Equatable, Sendable {
    public var coreTimeRelativeLimit: Double
    public var coreTimeAbsoluteMs: Double

    public var appTimeRelativeLimit: Double
    public var appTimeAbsoluteMs: Double

    public var peakMemoryRelativeLimit: Double
    public var peakMemoryAbsoluteBytes: UInt64

    public var allocationRelativeLimit: Double
    public var allocationAbsoluteCount: UInt64

    public init(
        coreTimeRelativeLimit: Double = 0.15,
        coreTimeAbsoluteMs: Double = 2.0,
        appTimeRelativeLimit: Double = 0.20,
        appTimeAbsoluteMs: Double = 50.0,
        peakMemoryRelativeLimit: Double = 0.15,
        peakMemoryAbsoluteBytes: UInt64 = 10 * 1024 * 1024,
        allocationRelativeLimit: Double = 0.10,
        allocationAbsoluteCount: UInt64 = 1_000
    ) {
        self.coreTimeRelativeLimit = coreTimeRelativeLimit
        self.coreTimeAbsoluteMs = coreTimeAbsoluteMs
        self.appTimeRelativeLimit = appTimeRelativeLimit
        self.appTimeAbsoluteMs = appTimeAbsoluteMs
        self.peakMemoryRelativeLimit = peakMemoryRelativeLimit
        self.peakMemoryAbsoluteBytes = peakMemoryAbsoluteBytes
        self.allocationRelativeLimit = allocationRelativeLimit
        self.allocationAbsoluteCount = allocationAbsoluteCount
    }

    public static let specDefault = ThresholdPolicy()
}

/// Starting absolute user-facing ceilings from spec §7.8.
public enum AbsoluteBudgets {
    public static let defaultsMs: [String: Double] = [
        // Core benchmark budget (spec §7.8): reanchor.apply under 2 s for 2,000 entries on 1,200-page PDF.
        "reanchor.apply.pdf-1200p.2000": 2_000.0,
        // App timing budgets (spec §7.8) shared with perf.sh:
        "app.open.warm.tierS": 500.0,
        "app.open.warm.tierL": 1_500.0,
        "app.save.2000": 100.0,
        "app.annotations.paint.2000": 200.0,
    ]

    public static func budgetMs(for id: String, baselineOverride: Double? = nil) -> Double? {
        if let baselineOverride, baselineOverride > 0 {
            return baselineOverride
        }
        return defaultsMs[id]
    }
}

public struct MetricCheck: Codable, Equatable, Sendable {
    public var dimension: String
    public var passed: Bool
    public var actual: Double
    public var baseline: Double
    public var absoluteDelta: Double
    public var relativeDelta: Double
    public var reason: String

    public init(
        dimension: String,
        passed: Bool,
        actual: Double,
        baseline: Double,
        absoluteDelta: Double,
        relativeDelta: Double,
        reason: String
    ) {
        self.dimension = dimension
        self.passed = passed
        self.actual = actual
        self.baseline = baseline
        self.absoluteDelta = absoluteDelta
        self.relativeDelta = relativeDelta
        self.reason = reason
    }
}

public struct ComparisonOutcome: Codable, Equatable, Sendable {
    public var id: String
    public var passed: Bool
    public var hasBaseline: Bool
    public var checks: [MetricCheck]

    public init(id: String, passed: Bool, hasBaseline: Bool, checks: [MetricCheck]) {
        self.id = id
        self.passed = passed
        self.hasBaseline = hasBaseline
        self.checks = checks
    }

    public var failures: [MetricCheck] {
        checks.filter { !$0.passed }
    }
}

public struct EvaluatedBenchmark: Codable, Equatable, Sendable {
    public var id: String
    public var initial: BenchResult
    public var initialOutcome: ComparisonOutcome
    public var rerun: BenchResult?
    public var rerunOutcome: ComparisonOutcome?
    public var passed: Bool
    public var recoveredOnRerun: Bool

    public init(
        id: String,
        initial: BenchResult,
        initialOutcome: ComparisonOutcome,
        rerun: BenchResult? = nil,
        rerunOutcome: ComparisonOutcome? = nil,
        passed: Bool,
        recoveredOnRerun: Bool
    ) {
        self.id = id
        self.initial = initial
        self.initialOutcome = initialOutcome
        self.rerun = rerun
        self.rerunOutcome = rerunOutcome
        self.passed = passed
        self.recoveredOnRerun = recoveredOnRerun
    }

    public var finalResult: BenchResult { rerun ?? initial }
    public var finalOutcome: ComparisonOutcome { rerunOutcome ?? initialOutcome }
}

public enum BenchComparator {
    public static func compare(
        result: BenchResult,
        baseline: BaselineEntry?,
        kind: MetricKind = .coreBench,
        policy: ThresholdPolicy = .specDefault,
        budgetMs: Double? = nil
    ) -> ComparisonOutcome {
        var checks: [MetricCheck] = []

        if let baseline {
            let timeRelLimit = kind == .coreBench ? policy.coreTimeRelativeLimit : policy.appTimeRelativeLimit
            let timeAbsLimit = kind == .coreBench ? policy.coreTimeAbsoluteMs : policy.appTimeAbsoluteMs
            checks.append(checkDualThreshold(
                dimension: "wall_p50_ms",
                actual: result.metrics.wallP50Ms,
                baseline: baseline.wallP50Ms,
                relativeLimit: timeRelLimit,
                absoluteLimit: timeAbsLimit,
                unit: "ms"
            ))

            checks.append(checkDualThreshold(
                dimension: "peak_memory_delta_bytes",
                actual: Double(result.metrics.peakMemoryDeltaBytes),
                baseline: Double(baseline.peakMemoryDeltaBytes),
                relativeLimit: policy.peakMemoryRelativeLimit,
                absoluteLimit: Double(policy.peakMemoryAbsoluteBytes),
                unit: "bytes"
            ))

            if baseline.allocationCount > 0 {
                checks.append(checkDualThreshold(
                    dimension: "allocation_count",
                    actual: Double(result.metrics.allocationCount),
                    baseline: Double(baseline.allocationCount),
                    relativeLimit: policy.allocationRelativeLimit,
                    absoluteLimit: Double(policy.allocationAbsoluteCount),
                    unit: "allocs"
                ))
            }
        }

        if let ceiling = AbsoluteBudgets.budgetMs(for: result.id, baselineOverride: budgetMs ?? baseline?.budgetMs) {
            let delta = result.metrics.wallP50Ms - ceiling
            let rel = ceiling > 0 ? (delta / ceiling) : 0
            let passed = result.metrics.wallP50Ms <= ceiling
            let reason = passed
                ? String(format: "%.3f ms <= %.1f ms budget", result.metrics.wallP50Ms, ceiling)
                : String(format: "%.3f ms exceeded %.1f ms absolute budget (+%.3f ms)", result.metrics.wallP50Ms, ceiling, delta)
            checks.append(MetricCheck(
                dimension: "absolute_budget_ms",
                passed: passed,
                actual: result.metrics.wallP50Ms,
                baseline: ceiling,
                absoluteDelta: delta,
                relativeDelta: rel,
                reason: reason
            ))
        }

        return ComparisonOutcome(
            id: result.id,
            passed: checks.allSatisfy(\.passed),
            hasBaseline: baseline != nil,
            checks: checks
        )
    }

    public static func checkDualThreshold(
        dimension: String,
        actual: Double,
        baseline: Double,
        relativeLimit: Double,
        absoluteLimit: Double,
        unit: String
    ) -> MetricCheck {
        let absDelta = actual - baseline
        let relDelta: Double
        if baseline > 0 {
            relDelta = absDelta / baseline
        } else {
            relDelta = absDelta > 0 ? .infinity : 0
        }

        let crossesAbsolute = absDelta > absoluteLimit
        let crossesRelative = relDelta > relativeLimit
        let failed = crossesAbsolute && crossesRelative
        let pctText = relDelta.isFinite ? String(format: "%+.1f%%", relDelta * 100.0) : "+inf%"
        let reason: String
        if failed {
            reason = String(
                format: "REGRESSION: %.3f %@ vs baseline %.3f %@ (%@, %+.3f %@; limits >+%.0f%% AND >+%.1f %@)",
                actual, unit, baseline, unit, pctText, absDelta, unit, relativeLimit * 100.0, absoluteLimit, unit
            )
        } else {
            reason = String(
                format: "OK: %.3f %@ vs baseline %.3f %@ (%@, %+.3f %@)",
                actual, unit, baseline, unit, pctText, absDelta, unit
            )
        }
        return MetricCheck(
            dimension: dimension,
            passed: !failed,
            actual: actual,
            baseline: baseline,
            absoluteDelta: absDelta,
            relativeDelta: relDelta.isFinite ? relDelta : 999.0,
            reason: reason
        )
    }

    public static func runWithRerunOnce(
        id: String,
        baseline: BaselineEntry?,
        kind: MetricKind = .coreBench,
        policy: ThresholdPolicy = .specDefault,
        budgetMs: Double? = nil,
        onRerun: ((ComparisonOutcome) -> Void)? = nil,
        execute: () throws -> BenchResult
    ) throws -> EvaluatedBenchmark {
        let first = try execute()
        let firstOutcome = compare(result: first, baseline: baseline, kind: kind, policy: policy, budgetMs: budgetMs)
        if firstOutcome.passed {
            return EvaluatedBenchmark(
                id: id,
                initial: first,
                initialOutcome: firstOutcome,
                rerun: nil,
                rerunOutcome: nil,
                passed: true,
                recoveredOnRerun: false
            )
        }

        onRerun?(firstOutcome)
        let second = try execute()
        let secondOutcome = compare(result: second, baseline: baseline, kind: kind, policy: policy, budgetMs: budgetMs)
        return EvaluatedBenchmark(
            id: id,
            initial: first,
            initialOutcome: firstOutcome,
            rerun: second,
            rerunOutcome: secondOutcome,
            passed: secondOutcome.passed,
            recoveredOnRerun: secondOutcome.passed
        )
    }
}
