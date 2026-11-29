import Foundation
import ReaderBenchCore
import XCTest

final class AppTimingEvaluatorTests: XCTestCase {
    func testParsesRawMetricsJSONLAndAggregatesTenRepetitions() {
        let lines = (1...10).map { i -> String in
            let ms = 100.0 + Double(i) * 10.0 // 110, 120, ..., 200 -> p50 = 155, p90 = 191
            return #"{"document":"/private/tmp/r/text-10p.pdf","durationMs":\#(ms),"info":{"kind":"pdf"},"name":"open.cold","timestamp":170000000\#(i).0}"#
        }.joined(separator: "\n")

        let parsed = AppTimingEvaluator.parseJSONL(lines + "\n\n")
        XCTAssertEqual(parsed.count, 10)
        XCTAssertEqual(parsed.first?.name, "open.cold")
        XCTAssertEqual(parsed.first?.document, "/private/tmp/r/text-10p.pdf")
        XCTAssertEqual(parsed.first?.info?["kind"], "pdf")

        let aggs = AppTimingEvaluator.aggregate(samples: parsed)
        XCTAssertEqual(aggs.count, 1)
        let agg = aggs[0]
        XCTAssertEqual(agg.id, "app.open.cold")
        XCTAssertEqual(agg.result.metrics.iterations, 10)
        XCTAssertEqual(agg.result.metrics.wallP50Ms, 155.0, accuracy: 0.01)
        XCTAssertEqual(agg.result.metrics.wallP90Ms, 191.0, accuracy: 0.01)
        XCTAssertEqual(agg.result.metrics.wallMinMs, 110.0, accuracy: 0.01)
        XCTAssertEqual(agg.result.metrics.wallMaxMs, 200.0, accuracy: 0.01)
    }

    func testEnrichedSamplesKeyByBookIdExceptLaunch() {
        let samples = [
            AppTimingSample(name: "launch", durationMs: 320, bookId: "pdf-text-10p", bookFormat: "pdf", bookTier: "S"),
            AppTimingSample(name: "launch", durationMs: 340, bookId: "epub-v3-nav", bookFormat: "epub", bookTier: "S"),
            AppTimingSample(name: "open.warm", durationMs: 95, bookId: "pdf-text-10p", bookFormat: "pdf", bookTier: "S"),
            AppTimingSample(name: "open.warm", durationMs: 140, bookId: "epub-v3-nav", bookFormat: "epub", bookTier: "S"),
            AppTimingSample(name: "bookText", durationMs: 320, info: ["source": "extracted"], bookId: "pdf-text-10p", bookFormat: "pdf", bookTier: "S"),
            AppTimingSample(name: "bookText", durationMs: 2.0, info: ["source": "cache"], bookId: "pdf-text-10p", bookFormat: "pdf", bookTier: "S"),
        ]
        let aggs = AppTimingEvaluator.aggregate(samples: samples)
        let ids = aggs.map(\.id)
        XCTAssertEqual(ids, [
            "app.bookText.cached.pdf-text-10p",
            "app.bookText.pdf-text-10p",
            "app.launch",
            "app.open.warm.epub-v3-nav",
            "app.open.warm.pdf-text-10p",
        ])
        let launchAgg = aggs.first { $0.id == "app.launch" }
        XCTAssertEqual(launchAgg?.result.metrics.iterations, 2)
        XCTAssertEqual(launchAgg?.result.metrics.wallP50Ms ?? 0, 330.0, accuracy: 0.01)
    }

    func testDualThresholdRequiresBothTwentyPercentAndFiftyMs() {
        let baselines: [String: BaselineEntry] = [
            "app.save.pdf-text-10p": makeBaseline(id: "app.save.pdf-text-10p", p50: 20.0),
            "app.open.cold.pdf-1200p": makeBaseline(id: "app.open.cold.pdf-1200p", p50: 1_000.0),
            "app.find.pdf-text-10p": makeBaseline(id: "app.find.pdf-text-10p", p50: 200.0),
        ]

        // 1. +100% relative (20 -> 40) but only +20ms (< 50ms) => MUST PASS
        // 2. +100ms absolute (1000 -> 1100) but only +10% (< 20%) => MUST PASS
        // 3. +30% AND +60ms (200 -> 260) => MUST FAIL
        let samples = [
            AppTimingSample(name: "save", durationMs: 40.0, bookId: "pdf-text-10p", bookTier: "S"),
            AppTimingSample(name: "open.cold", durationMs: 1_100.0, bookId: "pdf-1200p", bookTier: "L"),
            AppTimingSample(name: "find", durationMs: 260.0, bookId: "pdf-text-10p", bookTier: "S"),
        ]

        let report = AppTimingEvaluator.evaluate(
            initialSamples: samples,
            baselines: baselines
        )
        XCTAssertFalse(report.passed)
        XCTAssertEqual(report.failedCases.map(\.id), ["app.find.pdf-text-10p"])
        let byID = Dictionary(uniqueKeysWithValues: report.evaluations.map { ($0.id, $0) })
        XCTAssertTrue(byID["app.save.pdf-text-10p"]?.effectivePassed == true)
        XCTAssertTrue(byID["app.open.cold.pdf-1200p"]?.effectivePassed == true)
        XCTAssertFalse(byID["app.find.pdf-text-10p"]?.effectivePassed == true)
    }

    func testAbsoluteBudgetsEnforcedForWarmOpenSaveAndPaint() {
        let samples = [
            // Tier S open.warm > 500ms => FAIL
            AppTimingSample(name: "open.warm", durationMs: 540.0, bookId: "pdf-text-10p", bookTier: "S"),
            // Tier L open.warm <= 1500ms => PASS
            AppTimingSample(name: "open.warm", durationMs: 1_450.0, bookId: "pdf-1200p", bookTier: "L"),
            // save with 2,000 entries > 100ms => FAIL
            AppTimingSample(name: "save", durationMs: 125.0, info: ["entries": "2000"], bookId: "pdf-1200p", bookTier: "L"),
            // annotations.paint with 2,000 highlights > 200ms => FAIL
            AppTimingSample(name: "annotations.paint", durationMs: 230.0, info: ["highlights": "2000"], bookId: "pdf-1200p", bookTier: "L"),
        ]

        let report = AppTimingEvaluator.evaluate(initialSamples: samples, baselines: [:])
        XCTAssertFalse(report.passed)
        XCTAssertEqual(
            Set(report.failedCases.map(\.id)),
            Set([
                "app.open.warm.pdf-text-10p",
                "app.save.pdf-1200p",
                "app.annotations.paint.pdf-1200p",
            ])
        )
    }

    func testRerunOnceRecoversTransientSpikeAndFailsConfirmedRegression() {
        let baselines: [String: BaselineEntry] = [
            "app.find.pdf-text-10p": makeBaseline(id: "app.find.pdf-text-10p", p50: 100.0),
            "app.page.turn.pdf-text-10p": makeBaseline(id: "app.page.turn.pdf-text-10p", p50: 100.0),
        ]

        let initial = [
            AppTimingSample(name: "find", durationMs: 200.0, bookId: "pdf-text-10p", bookTier: "S"),
            AppTimingSample(name: "page.turn", durationMs: 210.0, bookId: "pdf-text-10p", bookTier: "S"),
        ]
        let rerun = [
            AppTimingSample(name: "find", durationMs: 108.0, bookId: "pdf-text-10p", bookTier: "S"),
            AppTimingSample(name: "page.turn", durationMs: 220.0, bookId: "pdf-text-10p", bookTier: "S"),
        ]

        let report = AppTimingEvaluator.evaluate(
            initialSamples: initial,
            rerunSamples: rerun,
            baselines: baselines
        )
        XCTAssertFalse(report.passed)
        XCTAssertEqual(report.failedCases.map(\.id), ["app.page.turn.pdf-text-10p"])
        let byID = Dictionary(uniqueKeysWithValues: report.evaluations.map { ($0.id, $0) })
        XCTAssertTrue(byID["app.find.pdf-text-10p"]?.evaluation.recoveredOnRerun == true)
        XCTAssertTrue(byID["app.find.pdf-text-10p"]?.effectivePassed == true)
        XCTAssertFalse(byID["app.page.turn.pdf-text-10p"]?.effectivePassed == true)
    }

    func testVMCaveatNeverFailsAndRefusesBaselineUpdate() {
        XCTAssertTrue(MachineProfile.isVirtualMachine(environment: ["READER_BENCH_IS_VM": "1"]))
        XCTAssertFalse(MachineProfile.isVirtualMachine(environment: ["READER_BENCH_IS_VM": "0"]))

        let baselines: [String: BaselineEntry] = [
            "app.tts.firstAudio.pdf-text-10p": makeBaseline(id: "app.tts.firstAudio.pdf-text-10p", p50: 250.0),
        ]
        let samples = [
            AppTimingSample(name: "tts.firstAudio", durationMs: 1_500.0, bookId: "pdf-text-10p", bookTier: "S"),
        ]

        let vmReport = AppTimingEvaluator.evaluate(
            initialSamples: samples,
            baselines: baselines,
            isVirtualMachine: true
        )
        XCTAssertTrue(vmReport.isVirtualMachine)
        XCTAssertTrue(vmReport.passed)
        XCTAssertTrue(vmReport.failedCases.isEmpty)
        XCTAssertTrue(vmReport.evaluations.first?.vmExempt == true)

        let aggs = AppTimingEvaluator.aggregate(samples: samples)
        let (merged, skipped) = AppTimingEvaluator.mergeBaselines(
            aggregates: aggs,
            existing: baselines,
            isVirtualMachine: true
        )
        XCTAssertEqual(merged, baselines)
        XCTAssertEqual(skipped, ["app.tts.firstAudio.pdf-text-10p"])
    }

    func testBaselineFilePreservesBothBenchmarksAndAppTimingsAndFormatsReport() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("reader-bench-app-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let machine = MachineProfile(hardwareModel: "Mac16,10", memoryGB: 16, osVersion: "26.2", displayScale: 1.0)
        let baselineURL = tmp.appendingPathComponent("baseline.json")
        let file = BaselineFile(
            machineKey: machine.key,
            machine: machine,
            recordedAt: "2026-11-29T00:00:00Z",
            gitCommit: "abc1234",
            benchmarks: ["fingerprint.pdf-text-10p": makeBaseline(id: "fingerprint.pdf-text-10p", p50: 0.02)],
            appTimings: ["app.open.warm.pdf-text-10p": makeBaseline(id: "app.open.warm.pdf-text-10p", p50: 85.0)]
        )
        try file.write(to: baselineURL)
        let reloaded = try BaselineFile.load(from: baselineURL)
        XCTAssertEqual(reloaded, file)

        let historyURL = tmp.appendingPathComponent("history.jsonl")
        let coreMetrics = BenchMetrics(
            wallP50Ms: 0.02, wallP90Ms: 0.03, wallMinMs: 0.01, wallMaxMs: 0.04,
            cpuP50Ms: 0.02, peakMemoryBytes: 1024, peakMemoryDeltaBytes: 0,
            allocationCount: 16, allocatedBytes: 512, iterations: 15
        )
        let appMetrics = BenchMetrics(
            wallP50Ms: 85.0, wallP90Ms: 92.0, wallMinMs: 79.0, wallMaxMs: 98.0,
            cpuP50Ms: 0, peakMemoryBytes: 0, peakMemoryDeltaBytes: 0,
            allocationCount: 0, allocatedBytes: 0, iterations: 10
        )
        try HistoryStore.append(
            HistoryRecord(
                timestamp: "2026-11-29T00:00:00Z",
                gitCommit: "abc1234",
                machineKey: machine.key,
                tier: "S",
                passed: true,
                results: [
                    BenchResult(id: "fingerprint.pdf-text-10p", family: "fingerprint", tier: "S", input: "pdf-text-10p", metrics: coreMetrics),
                    BenchResult(id: "app.open.warm.pdf-text-10p", family: "app.open.warm", tier: "S", input: "pdf-text-10p", metrics: appMetrics),
                ]
            ),
            to: historyURL
        )
        let records = try HistoryStore.load(from: historyURL)
        let summaries = HistoryStore.summarize(records: records, machineKey: machine.key)
        let reportText = HistoryStore.formatReport(summaries: summaries, machineKey: machine.key, sourcePath: historyURL.path)
        XCTAssertTrue(reportText.contains("Core benchmarks:"))
        XCTAssertTrue(reportText.contains("App timings:"))
        XCTAssertTrue(reportText.contains("app.open.warm.pdf-text-10p"))
    }

    private func makeBaseline(id: String, p50: Double) -> BaselineEntry {
        BaselineEntry(
            family: id,
            tier: "S",
            input: id,
            wallP50Ms: p50,
            wallP90Ms: p50 * 1.1,
            cpuP50Ms: 0,
            peakMemoryBytes: 0,
            peakMemoryDeltaBytes: 0,
            allocationCount: 0,
            allocatedBytes: 0,
            iterations: 10
        )
    }
}
