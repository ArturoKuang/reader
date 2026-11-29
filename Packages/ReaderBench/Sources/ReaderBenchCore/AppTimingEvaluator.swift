import Foundation

/// One timing sample from `$READER_TEST_METRICS` or `reader-flow --metrics-output` JSONL.
public struct AppTimingSample: Codable, Equatable, Sendable {
    public var name: String
    public var durationMs: Double
    public var timestamp: Double
    public var document: String?
    public var info: [String: String]?
    public var flow: String?
    public var label: String?
    public var bookId: String?
    public var bookFormat: String?
    public var bookTier: String?
    public var storage: String?

    public init(
        name: String,
        durationMs: Double,
        timestamp: Double = 0,
        document: String? = nil,
        info: [String: String]? = nil,
        flow: String? = nil,
        label: String? = nil,
        bookId: String? = nil,
        bookFormat: String? = nil,
        bookTier: String? = nil,
        storage: String? = nil
    ) {
        self.name = name
        self.durationMs = durationMs
        self.timestamp = timestamp
        self.document = document
        self.info = info
        self.flow = flow
        self.label = label
        self.bookId = bookId
        self.bookFormat = bookFormat
        self.bookTier = bookTier
        self.storage = storage
    }
}

/// Aggregated statistics for one canonical app-timing metric across repetitions.
public struct AppTimingAggregate: Codable, Equatable, Sendable {
    public var id: String
    public var interval: String
    public var tier: String
    public var bookId: String?
    public var bookFormat: String?
    public var flow: String?
    public var defaultBudgetMs: Double?
    public var result: BenchResult

    public init(
        id: String,
        interval: String,
        tier: String,
        bookId: String? = nil,
        bookFormat: String? = nil,
        flow: String? = nil,
        defaultBudgetMs: Double? = nil,
        result: BenchResult
    ) {
        self.id = id
        self.interval = interval
        self.tier = tier
        self.bookId = bookId
        self.bookFormat = bookFormat
        self.flow = flow
        self.defaultBudgetMs = defaultBudgetMs
        self.result = result
    }
}

public struct FailedAppTimingCase: Codable, Equatable, Sendable {
    public var id: String
    public var interval: String
    public var bookId: String?
    public var bookFormat: String?
    public var flow: String?

    public init(id: String, interval: String, bookId: String? = nil, bookFormat: String? = nil, flow: String? = nil) {
        self.id = id
        self.interval = interval
        self.bookId = bookId
        self.bookFormat = bookFormat
        self.flow = flow
    }
}

public struct EvaluatedAppTiming: Codable, Equatable, Sendable {
    public var id: String
    public var interval: String
    public var tier: String
    public var bookId: String?
    public var bookFormat: String?
    public var flow: String?
    public var evaluation: EvaluatedBenchmark
    public var vmExempt: Bool

    public init(
        id: String,
        interval: String,
        tier: String,
        bookId: String? = nil,
        bookFormat: String? = nil,
        flow: String? = nil,
        evaluation: EvaluatedBenchmark,
        vmExempt: Bool = false
    ) {
        self.id = id
        self.interval = interval
        self.tier = tier
        self.bookId = bookId
        self.bookFormat = bookFormat
        self.flow = flow
        self.evaluation = evaluation
        self.vmExempt = vmExempt
    }

    public var effectivePassed: Bool {
        vmExempt || evaluation.passed
    }
}

public struct AppTimingEvaluationReport: Codable, Equatable, Sendable {
    public var isVirtualMachine: Bool
    public var passed: Bool
    public var evaluations: [EvaluatedAppTiming]
    public var failedCases: [FailedAppTimingCase]

    public init(
        isVirtualMachine: Bool,
        passed: Bool,
        evaluations: [EvaluatedAppTiming],
        failedCases: [FailedAppTimingCase]
    ) {
        self.isVirtualMachine = isVirtualMachine
        self.passed = passed
        self.evaluations = evaluations
        self.failedCases = failedCases
    }
}

/// Parses `$READER_TEST_METRICS` / `reader-flow` JSONL, aggregates p50/p90 across repetitions,
/// applies spec §7.8 app-timing dual-thresholds (+20% AND +50 ms) + absolute ceilings + rerun-once,
/// and enforces the VM caveat (`kern.hv_vmm_present == 1`).
public enum AppTimingEvaluator {
    public static func parseJSONL(_ text: String) -> [AppTimingSample] {
        let decoder = JSONDecoder()
        var samples: [AppTimingSample] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let sample = try? decoder.decode(AppTimingSample.self, from: Data(trimmed.utf8)) {
                samples.append(sample)
            }
        }
        return samples
    }

    public static func loadJSONL(from url: URL) throws -> [AppTimingSample] {
        let text = try String(contentsOf: url, encoding: .utf8)
        return parseJSONL(text)
    }

    public static func metricID(for sample: AppTimingSample) -> String {
        if sample.name == "launch" {
            return "app.launch"
        }
        let qualifier: String
        if sample.name == "bookText", sample.info?["source"] == "cache" {
            qualifier = "bookText.cached"
        } else {
            qualifier = sample.name
        }
        if let bookId = sample.bookId, !bookId.isEmpty {
            return "app.\(qualifier).\(bookId)"
        }
        return "app.\(qualifier)"
    }

    public static func defaultBudgetMs(
        id: String,
        interval: String,
        tier: String,
        samples: [AppTimingSample],
        baselineOverride: Double? = nil
    ) -> Double? {
        if let baselineOverride, baselineOverride > 0 {
            return baselineOverride
        }
        if let explicit = AbsoluteBudgets.defaultsMs[id] {
            return explicit
        }
        switch interval {
        case "open.warm":
            if tier.uppercased() == "L" { return 1_500.0 }
            return 500.0
        case "save":
            let maxEntries = samples.compactMap { $0.info?["entries"].flatMap(Int.init) }.max() ?? 0
            if maxEntries >= 2_000 || id.contains(".2000") {
                return 100.0
            }
            return nil
        case "annotations.paint":
            let maxHighlights = samples.compactMap { $0.info?["highlights"].flatMap(Int.init) }.max() ?? 0
            if maxHighlights >= 2_000 || id.contains(".2000") {
                return 200.0
            }
            return nil
        default:
            return nil
        }
    }

    public static func aggregate(samples: [AppTimingSample]) -> [AppTimingAggregate] {
        var grouped: [String: [AppTimingSample]] = [:]
        for sample in samples where sample.durationMs.isFinite && sample.durationMs >= 0 {
            let id = metricID(for: sample)
            grouped[id, default: []].append(sample)
        }

        return grouped.keys.sorted().compactMap { id -> AppTimingAggregate? in
            guard let group = grouped[id], let first = group.first else { return nil }
            let durations = group.map(\.durationMs)
            let tier = group.compactMap(\.bookTier).first ?? "S"
            let bookId = first.name == "launch" ? nil : group.compactMap(\.bookId).first
            let bookFormat = first.name == "launch" ? nil : group.compactMap(\.bookFormat).first
            let flow = group.compactMap(\.flow).first
            let input = bookId ?? first.document ?? first.name
            let metrics = BenchMetrics(
                wallP50Ms: roundMetric(BenchStatistics.p50(durations)),
                wallP90Ms: roundMetric(BenchStatistics.p90(durations)),
                wallMinMs: roundMetric(durations.min() ?? 0),
                wallMaxMs: roundMetric(durations.max() ?? 0),
                cpuP50Ms: 0,
                peakMemoryBytes: 0,
                peakMemoryDeltaBytes: 0,
                allocationCount: 0,
                allocatedBytes: 0,
                iterations: durations.count
            )
            let benchResult = BenchResult(
                id: id,
                family: "app.\(first.name)",
                tier: tier,
                input: input,
                metrics: metrics
            )
            let budget = defaultBudgetMs(id: id, interval: first.name, tier: tier, samples: group)
            return AppTimingAggregate(
                id: id,
                interval: first.name,
                tier: tier,
                bookId: bookId,
                bookFormat: bookFormat,
                flow: flow,
                defaultBudgetMs: budget,
                result: benchResult
            )
        }
    }

    public static func evaluate(
        initialSamples: [AppTimingSample],
        rerunSamples: [AppTimingSample]? = nil,
        baselines: [String: BaselineEntry],
        policy: ThresholdPolicy = .specDefault,
        isVirtualMachine: Bool = false,
        compareEnabled: Bool = true
    ) -> AppTimingEvaluationReport {
        let initialAggs = aggregate(samples: initialSamples)
        let rerunMap: [String: AppTimingAggregate]
        if let rerunSamples, !rerunSamples.isEmpty {
            rerunMap = Dictionary(uniqueKeysWithValues: aggregate(samples: rerunSamples).map { ($0.id, $0) })
        } else {
            rerunMap = [:]
        }

        var evaluated: [EvaluatedAppTiming] = []
        var failedCases: [FailedAppTimingCase] = []

        for agg in initialAggs {
            let baseline = compareEnabled ? baselines[agg.id] : nil
            let budget = compareEnabled ? (baseline?.budgetMs ?? agg.defaultBudgetMs) : nil

            let initialOutcome: ComparisonOutcome
            if compareEnabled {
                initialOutcome = BenchComparator.compare(
                    result: agg.result,
                    baseline: baseline,
                    kind: .appTiming,
                    policy: policy,
                    budgetMs: budget
                )
            } else {
                initialOutcome = ComparisonOutcome(id: agg.id, passed: true, hasBaseline: baseline != nil, checks: [])
            }

            let eval: EvaluatedBenchmark
            if initialOutcome.passed {
                eval = EvaluatedBenchmark(
                    id: agg.id,
                    initial: agg.result,
                    initialOutcome: initialOutcome,
                    passed: true,
                    recoveredOnRerun: false
                )
            } else if let rerunAgg = rerunMap[agg.id] {
                let rerunOutcome = BenchComparator.compare(
                    result: rerunAgg.result,
                    baseline: baseline,
                    kind: .appTiming,
                    policy: policy,
                    budgetMs: budget
                )
                eval = EvaluatedBenchmark(
                    id: agg.id,
                    initial: agg.result,
                    initialOutcome: initialOutcome,
                    rerun: rerunAgg.result,
                    rerunOutcome: rerunOutcome,
                    passed: rerunOutcome.passed,
                    recoveredOnRerun: rerunOutcome.passed
                )
            } else {
                eval = EvaluatedBenchmark(
                    id: agg.id,
                    initial: agg.result,
                    initialOutcome: initialOutcome,
                    passed: false,
                    recoveredOnRerun: false
                )
            }

            let vmExempt = isVirtualMachine && !eval.passed
            let item = EvaluatedAppTiming(
                id: agg.id,
                interval: agg.interval,
                tier: agg.tier,
                bookId: agg.bookId,
                bookFormat: agg.bookFormat,
                flow: agg.flow,
                evaluation: eval,
                vmExempt: vmExempt
            )
            evaluated.append(item)
            if !item.effectivePassed {
                failedCases.append(FailedAppTimingCase(
                    id: agg.id,
                    interval: agg.interval,
                    bookId: agg.bookId,
                    bookFormat: agg.bookFormat,
                    flow: agg.flow
                ))
            }
        }

        let overallPassed = isVirtualMachine || evaluated.allSatisfy(\.effectivePassed)
        return AppTimingEvaluationReport(
            isVirtualMachine: isVirtualMachine,
            passed: overallPassed,
            evaluations: evaluated,
            failedCases: failedCases
        )
    }

    /// Merges newly measured app timings into the baseline dictionary.
    /// Enforces spec §7.8 VM caveat: never writes `tts.*` baselines (or VM app baselines) from a VM.
    public static func mergeBaselines(
        aggregates: [AppTimingAggregate],
        existing: [String: BaselineEntry],
        isVirtualMachine: Bool
    ) -> (merged: [String: BaselineEntry], skippedVMIds: [String]) {
        var merged = existing
        var skipped: [String] = []
        for agg in aggregates {
            if isVirtualMachine {
                skipped.append(agg.id)
                continue
            }
            let existingBudget = merged[agg.id]?.budgetMs
            let budget = existingBudget ?? agg.defaultBudgetMs
            merged[agg.id] = BaselineEntry(from: agg.result, budgetMs: budget)
        }
        return (merged, skipped)
    }

    private static func roundMetric(_ value: Double) -> Double {
        (value * 1_000.0).rounded() / 1_000.0
    }
}
