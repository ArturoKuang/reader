import Foundation
import ReaderBenchCore
import XCTest

final class BenchComparisonTests: XCTestCase {
    private func makeResult(
        id: String = "sample.bench",
        wallP50Ms: Double,
        peakMemoryDeltaBytes: UInt64 = 1_000_000,
        allocationCount: UInt64 = 10_000
    ) -> BenchResult {
        BenchResult(
            id: id,
            family: "sample",
            tier: "L",
            input: "test",
            metrics: BenchMetrics(
                wallP50Ms: wallP50Ms,
                wallP90Ms: wallP50Ms * 1.1,
                wallMinMs: wallP50Ms * 0.95,
                wallMaxMs: wallP50Ms * 1.15,
                cpuP50Ms: wallP50Ms * 0.9,
                peakMemoryBytes: 50_000_000 + peakMemoryDeltaBytes,
                peakMemoryDeltaBytes: peakMemoryDeltaBytes,
                allocationCount: allocationCount,
                allocatedBytes: allocationCount * 64,
                iterations: 5
            )
        )
    }

    private func makeBaseline(
        wallP50Ms: Double,
        peakMemoryDeltaBytes: UInt64 = 1_000_000,
        allocationCount: UInt64 = 10_000,
        budgetMs: Double? = nil
    ) -> BaselineEntry {
        BaselineEntry(
            family: "sample",
            tier: "L",
            input: "test",
            wallP50Ms: wallP50Ms,
            wallP90Ms: wallP50Ms * 1.1,
            cpuP50Ms: wallP50Ms * 0.9,
            peakMemoryBytes: 50_000_000 + peakMemoryDeltaBytes,
            peakMemoryDeltaBytes: peakMemoryDeltaBytes,
            allocationCount: allocationCount,
            allocatedBytes: allocationCount * 64,
            iterations: 5,
            budgetMs: budgetMs
        )
    }

    func testCoreTimeDualThresholdBoundaries() {
        let smallFast = BenchComparator.compare(
            result: makeResult(wallP50Ms: 1.5),
            baseline: makeBaseline(wallP50Ms: 1.0),
            kind: .coreBench
        )
        XCTAssertTrue(smallFast.passed)

        let largeSmallPct = BenchComparator.compare(
            result: makeResult(wallP50Ms: 110.0),
            baseline: makeBaseline(wallP50Ms: 100.0),
            kind: .coreBench
        )
        XCTAssertTrue(largeSmallPct.passed)

        let exactBoundary = BenchComparator.compare(
            result: makeResult(wallP50Ms: 23.0),
            baseline: makeBaseline(wallP50Ms: 20.0),
            kind: .coreBench
        )
        XCTAssertTrue(exactBoundary.passed)

        let bothCrossed = BenchComparator.compare(
            result: makeResult(wallP50Ms: 23.2),
            baseline: makeBaseline(wallP50Ms: 20.0),
            kind: .coreBench
        )
        XCTAssertFalse(bothCrossed.passed)
        XCTAssertEqual(bothCrossed.failures.map(\.dimension), ["wall_p50_ms"])

        let faster = BenchComparator.compare(
            result: makeResult(wallP50Ms: 12.0),
            baseline: makeBaseline(wallP50Ms: 20.0),
            kind: .coreBench
        )
        XCTAssertTrue(faster.passed)
    }

    func testAppTimingDualThresholdBoundaries() {
        let belowAbs = BenchComparator.compare(
            result: makeResult(wallP50Ms: 140.0),
            baseline: makeBaseline(wallP50Ms: 100.0),
            kind: .appTiming
        )
        XCTAssertTrue(belowAbs.passed)

        let belowRel = BenchComparator.compare(
            result: makeResult(wallP50Ms: 580.0),
            baseline: makeBaseline(wallP50Ms: 500.0),
            kind: .appTiming
        )
        XCTAssertTrue(belowRel.passed)

        let both = BenchComparator.compare(
            result: makeResult(wallP50Ms: 500.0),
            baseline: makeBaseline(wallP50Ms: 400.0),
            kind: .appTiming
        )
        XCTAssertFalse(both.passed)
    }

    func testPeakMemoryDualThresholdBoundaries() {
        let mb: UInt64 = 1024 * 1024
        let belowAbs = BenchComparator.compare(
            result: makeResult(wallP50Ms: 20, peakMemoryDeltaBytes: 15 * mb),
            baseline: makeBaseline(wallP50Ms: 20, peakMemoryDeltaBytes: 10 * mb)
        )
        XCTAssertTrue(belowAbs.passed)

        let belowRel = BenchComparator.compare(
            result: makeResult(wallP50Ms: 20, peakMemoryDeltaBytes: 112 * mb),
            baseline: makeBaseline(wallP50Ms: 20, peakMemoryDeltaBytes: 100 * mb)
        )
        XCTAssertTrue(belowRel.passed)

        let both = BenchComparator.compare(
            result: makeResult(wallP50Ms: 20, peakMemoryDeltaBytes: 72 * mb),
            baseline: makeBaseline(wallP50Ms: 20, peakMemoryDeltaBytes: 60 * mb)
        )
        XCTAssertFalse(both.passed)
        XCTAssertEqual(both.failures.map(\.dimension), ["peak_memory_delta_bytes"])
    }

    func testAllocationDualThresholdBoundaries() {
        let belowAbs = BenchComparator.compare(
            result: makeResult(wallP50Ms: 20, allocationCount: 1_500),
            baseline: makeBaseline(wallP50Ms: 20, allocationCount: 1_000)
        )
        XCTAssertTrue(belowAbs.passed)

        let belowRel = BenchComparator.compare(
            result: makeResult(wallP50Ms: 20, allocationCount: 21_500),
            baseline: makeBaseline(wallP50Ms: 20, allocationCount: 20_000)
        )
        XCTAssertTrue(belowRel.passed)

        let both = BenchComparator.compare(
            result: makeResult(wallP50Ms: 20, allocationCount: 11_500),
            baseline: makeBaseline(wallP50Ms: 20, allocationCount: 10_000)
        )
        XCTAssertFalse(both.passed)
        XCTAssertEqual(both.failures.map(\.dimension), ["allocation_count"])
    }

    func testAbsoluteBudgetFailsEvenWithinBaseline() {
        let result = makeResult(id: "reanchor.apply.pdf-1200p.2000", wallP50Ms: 2_050.0)
        let baseline = makeBaseline(wallP50Ms: 2_000.0)
        let outcome = BenchComparator.compare(result: result, baseline: baseline)
        XCTAssertFalse(outcome.passed)
        XCTAssertEqual(outcome.failures.map(\.dimension), ["absolute_budget_ms"])
    }

    func testRerunOnceNoiseControl() throws {
        let baseline = makeBaseline(wallP50Ms: 20.0)

        var calls1 = 0
        let passImmediate = try BenchComparator.runWithRerunOnce(id: "b1", baseline: baseline) {
            calls1 += 1
            return self.makeResult(id: "b1", wallP50Ms: 21.0)
        }
        XCTAssertEqual(calls1, 1)
        XCTAssertTrue(passImmediate.passed)
        XCTAssertFalse(passImmediate.recoveredOnRerun)
        XCTAssertNil(passImmediate.rerun)

        var calls2 = 0
        var rerunHookCalled = false
        let recovered = try BenchComparator.runWithRerunOnce(
            id: "b2",
            baseline: baseline,
            onRerun: { _ in rerunHookCalled = true }
        ) {
            calls2 += 1
            return self.makeResult(id: "b2", wallP50Ms: calls2 == 1 ? 30.0 : 20.5)
        }
        XCTAssertEqual(calls2, 2)
        XCTAssertTrue(rerunHookCalled)
        XCTAssertTrue(recovered.passed)
        XCTAssertTrue(recovered.recoveredOnRerun)
        XCTAssertNotNil(recovered.rerun)

        var calls3 = 0
        let confirmedFail = try BenchComparator.runWithRerunOnce(id: "b3", baseline: baseline) {
            calls3 += 1
            return self.makeResult(id: "b3", wallP50Ms: 32.0)
        }
        XCTAssertEqual(calls3, 2)
        XCTAssertFalse(confirmedFail.passed)
        XCTAssertFalse(confirmedFail.recoveredOnRerun)
        XCTAssertNotNil(confirmedFail.rerun)
    }
}
