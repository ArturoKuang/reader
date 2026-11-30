import XCTest
@testable import ReaderE2ECore

final class MemoryGrowthGateTests: XCTestCase {
    private let mib = 1024.0 * 1024.0

    private func makeSamples(_ valuesMiB: [Double], pid: Int32 = 300) -> [MemorySample] {
        valuesMiB.enumerated().map { idx, val in
            MemorySample(
                cycle: idx,
                processes: [ProcessFootprint(pid: pid, name: "Reader", footprintBytes: UInt64(val * mib))]
            )
        }
    }

    func testRetainedStepGrowthEverySixCyclesFailsGate() {
        // +4.1 MiB every 6 post-warmup cycles (3 warmups, 0.50 MiB/cycle limit, 25 MiB total limit).
        // Under 12 total samples (9 evaluated), OLS is 0.615 MiB/cycle (> 0.50); Theil-Sen wrongly saw 0.256.
        let values12 = (0..<12).map { cycle in
            100.0 + Double(max(0, cycle - 3) / 6) * 4.1
        }
        let report12 = MemoryGrowthEvaluator.evaluate(samples: makeSamples(values12, pid: 301), thresholds: .default)
        XCTAssertFalse(report12.passed, "Retained +4.1 MiB step every 6 cycles (12 samples) must fail the gate")
        XCTAssertGreaterThan(report12.results[0].slopeMBPerCycle, 0.5)

        // Multi-step 18-sample variant (15 evaluated cycles, two +4.1 MiB steps).
        let values18 = (0..<18).map { cycle in
            100.0 + Double(max(0, cycle - 3) / 6) * 4.1
        }
        let report18 = MemoryGrowthEvaluator.evaluate(samples: makeSamples(values18, pid: 302), thresholds: .default)
        XCTAssertFalse(report18.passed, "Retained +4.1 MiB step every 6 cycles (18 samples) must fail the gate")
        XCTAssertGreaterThan(report18.results[0].slopeMBPerCycle, 0.5)
    }

    func testRetainedLastCycleJumpOfNineMiBFailsGate() {
        // +9 MiB retained on the final cycle of a 12-sample loop (3 warmups, 9 evaluated).
        // OLS is 0.600 MiB/cycle (> 0.50); Theil-Sen wrongly saw 0.000.
        let values = Array(repeating: 100.0, count: 11) + [109.0]
        let report = MemoryGrowthEvaluator.evaluate(samples: makeSamples(values, pid: 303), thresholds: .default)
        XCTAssertFalse(report.passed, "Retained +9 MiB jump on final cycle must fail the gate")
        XCTAssertGreaterThan(report.results[0].slopeMBPerCycle, 0.5)
    }

    func testRetainedFinalTwoCyclesGrowthOfThreeMiBEachFailsGate() {
        // Ten samples at 100 MiB, then 103 MiB, then 106 MiB (3 warmups, 9 evaluated).
        // OLS is 0.550 MiB/cycle (> 0.50); Theil-Sen wrongly saw 0.000.
        let values = Array(repeating: 100.0, count: 10) + [103.0, 106.0]
        let report = MemoryGrowthEvaluator.evaluate(samples: makeSamples(values, pid: 304), thresholds: .default)
        XCTAssertFalse(report.passed, "Retained +3 MiB on each of final two cycles must fail the gate")
        XCTAssertGreaterThan(report.results[0].slopeMBPerCycle, 0.5)
    }

    func testModestSteadyIntermittentAndLateOnsetLeaksStillFailGate() {
        // Steady 0.6 MiB/cycle leak (just above 0.50 limit).
        let steady = (0..<12).map { cycle in 100.0 + Double(max(0, cycle - 3)) * 0.6 }
        let steadyReport = MemoryGrowthEvaluator.evaluate(samples: makeSamples(steady, pid: 305), thresholds: .default)
        XCTAssertFalse(steadyReport.passed)
        XCTAssertEqual(steadyReport.results[0].slopeMBPerCycle, 0.6, accuracy: 0.02)

        // Intermittent +1.5 MiB every 2nd cycle.
        let intermittent = (0..<12).map { cycle in 100.0 + Double(max(0, cycle - 3) / 2) * 1.5 }
        let intermittentReport = MemoryGrowthEvaluator.evaluate(samples: makeSamples(intermittent, pid: 306), thresholds: .default)
        XCTAssertFalse(intermittentReport.passed)
        XCTAssertGreaterThan(intermittentReport.results[0].slopeMBPerCycle, 0.5)

        // Late-onset +1.5 MiB/cycle after flat start.
        let lateOnset = (0..<12).map { cycle in 100.0 + Double(max(0, cycle - 5)) * 1.5 }
        let lateReport = MemoryGrowthEvaluator.evaluate(samples: makeSamples(lateOnset, pid: 307), thresholds: .default)
        XCTAssertFalse(lateReport.passed)
        XCTAssertGreaterThan(lateReport.results[0].slopeMBPerCycle, 0.5)
    }
}
