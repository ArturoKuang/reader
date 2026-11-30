import XCTest
@testable import ReaderE2ECore

final class MemoryAndLeaksTests: XCTestCase {
    func testLeaksAllowlistAllowsAppleFrameworkLeaksAndRejectsReaderLeaks() {
        let allowlistText = """
        # Known macOS framework leaks
        com.apple.AppKit # AppKit cursor cache leak
        re:NSApplication.*_initCursor # macOS 26 cursor init
        """
        let allowlist = LeaksAllowlist.parse(allowlistText)
        XCTAssertEqual(allowlist.rules.count, 2)

        let allowlistedOutput = """
        Process 1234: 1 leak for 64 total leaked bytes.
        Leak: 0x600001234000  size=64  zone: MallocHelperZone
        \tCall stack: 0x180001000 com.apple.AppKit -[NSCursor _realize] | 0x180002000 start
        """
        let evalPass = LeaksChecker.evaluate(output: allowlistedOutput, allowlist: allowlist)
        XCTAssertTrue(evalPass.passed)
        XCTAssertEqual(evalPass.allowed.count, 1)
        XCTAssertEqual(evalPass.unallowed.count, 0)

        let unallowedOutput = """
        Process 1234: 2 leaks for 192 total leaked bytes.
        Leak: 0x600001234000  size=64  zone: MallocHelperZone
        \tCall stack: 0x180001000 com.apple.AppKit -[NSCursor _realize]
        Leak: 0x600005678000  size=128  zone: DefaultMallocZone
        \tCall stack: 0x100004200 Reader ReaderSession.loadHighlights() | 0x100001000 main
        """
        let evalFail = LeaksChecker.evaluate(output: unallowedOutput, allowlist: allowlist)
        XCTAssertFalse(evalFail.passed)
        XCTAssertEqual(evalFail.allowed.count, 1)
        XCTAssertEqual(evalFail.unallowed.count, 1)
        XCTAssertTrue(evalFail.failureSummary.contains("1 unallowed leak"))

        // Fail closed when leaks reports > 0 leaks without recognizable leak records
        let unparsedOutput = "Process 1234: 3 leaks for 512 total leaked bytes.\n(details truncated)\n"
        let evalClosed = LeaksChecker.evaluate(output: unparsedOutput, allowlist: allowlist)
        XCTAssertFalse(evalClosed.passed)

        // Fail closed when leaks cannot attach or emits no summary line at all
        let attachFailure = "leaks[9999]: cannot examine process 1234 (permission denied)\n"
        let evalAttach = LeaksChecker.evaluate(output: attachFailure, allowlist: allowlist)
        XCTAssertFalse(evalAttach.passed)
        XCTAssertFalse(evalAttach.summaryFound)
    }

    func testMemoryGrowthPassesAfterWarmupSpike() {
        let mb: UInt64 = 1024 * 1024
        // First 3 warm-up cycles jump by +40 MB, then memory stays flat around 100 MB.
        let valuesMB: [UInt64] = [60, 80, 100, 100, 101, 100, 101, 100, 100, 101]
        let samples = valuesMB.enumerated().map { idx, val in
            MemorySample(
                cycle: idx,
                processes: [ProcessFootprint(pid: 100, name: "Reader", footprintBytes: val * mb)]
            )
        }
        let report = MemoryGrowthEvaluator.evaluate(samples: samples, thresholds: .default)
        XCTAssertTrue(report.passed, "Expected warm-up spike to be ignored: \(report.failureSummary)")
        XCTAssertEqual(report.results.first?.evaluatedSamples, 7)
    }

    func testMemoryGrowthFailsOnLinearSlopeAboveHalfMBPerCycle() {
        let mb: UInt64 = 1024 * 1024
        // After 3 warm-up cycles, grows by 1 MB/cycle (slope = 1.0 > 0.5), total growth 9 MB (< 25 MB).
        let samples = (0..<13).map { cycle in
            let footprint = UInt64(100 + max(0, cycle - 3)) * mb
            return MemorySample(
                cycle: cycle,
                processes: [ProcessFootprint(pid: 100, name: "Reader", footprintBytes: footprint)]
            )
        }
        let report = MemoryGrowthEvaluator.evaluate(samples: samples, thresholds: .default)
        XCTAssertFalse(report.passed)
        XCTAssertEqual(report.results[0].slopeMBPerCycle, 1.0, accuracy: 0.01)
        XCTAssertTrue(report.failureSummary.contains("growth trend"))
    }

    func testMemoryGrowthFailsOnTotalGrowthAbove25MBPerProcess() {
        let kb: UInt64 = 1024
        // Gentle slope of 0.4 MB/cycle (< 0.5 limit) over 70 post-warmup cycles -> 27.6 MB total (> 25 MB limit).
        let samples = (0..<73).map { cycle in
            let webKB = UInt64(50_000) + UInt64(max(0, cycle - 3)) * 410 // ~0.4 MB/cycle
            return MemorySample(
                cycle: cycle,
                processes: [
                    ProcessFootprint(pid: 100, name: "Reader", footprintBytes: 80 * 1024 * kb),
                    ProcessFootprint(pid: 101, name: "WebContent", role: "webkit", footprintBytes: webKB * kb),
                ]
            )
        }
        let report = MemoryGrowthEvaluator.evaluate(samples: samples, thresholds: .default)
        XCTAssertFalse(report.passed)
        XCTAssertTrue(report.results.first { $0.name == "Reader" }?.passed == true)
        let web = report.results.first { $0.name == "WebContent" }
        XCTAssertEqual(web?.passed, false)
        XCTAssertTrue(report.failureSummary.contains("WebContent"))
        XCTAssertTrue(report.failureSummary.contains("total growth"))
    }
}
