import Foundation
import ReaderBenchCore
import XCTest

final class BaselineAndHistoryTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("reader-bench-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testBaselineFileRoundTrip() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let machine = MachineProfile(hardwareModel: "Mac16,10", memoryGB: 16, osVersion: "26.2", displayScale: 1.0, logicalCPUs: 10)
        let entry = BaselineEntry(
            family: "reanchor.apply",
            tier: "L",
            input: "pdf-1200p × 2000 entries",
            wallP50Ms: 420.5,
            wallP90Ms: 455.0,
            cpuP50Ms: 418.0,
            peakMemoryBytes: 64_000_000,
            peakMemoryDeltaBytes: 8_000_000,
            allocationCount: 150_000,
            allocatedBytes: 12_000_000,
            iterations: 5,
            budgetMs: 2_000.0
        )
        let file = BaselineFile(
            machineKey: machine.key,
            machine: machine,
            recordedAt: "2026-11-28T22:00:00Z",
            gitCommit: "1d4ec3d",
            benchmarks: ["reanchor.apply.pdf-1200p.2000": entry]
        )

        let url = dir.appendingPathComponent("baseline.json")
        try file.write(to: url)
        let loaded = try BaselineFile.load(from: url)
        XCTAssertEqual(loaded, file)
    }

    func testHistoryAppendSummarizeAndReport() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let historyURL = dir.appendingPathComponent("history.jsonl")
        let key = "Mac16,10-16GB-macOS26.2-scale1"

        func rec(_ ts: String, _ wall: Double) -> HistoryRecord {
            HistoryRecord(
                timestamp: ts,
                gitCommit: "abc1234",
                machineKey: key,
                tier: "L",
                passed: true,
                results: [
                    BenchResult(
                        id: "reanchor.apply.pdf-1200p.2000",
                        family: "reanchor.apply",
                        tier: "L",
                        input: "pdf-1200p × 2000 entries",
                        metrics: BenchMetrics(
                            wallP50Ms: wall,
                            wallP90Ms: wall + 10,
                            wallMinMs: wall - 5,
                            wallMaxMs: wall + 15,
                            cpuP50Ms: wall,
                            peakMemoryBytes: 50_000_000,
                            peakMemoryDeltaBytes: 4_000_000,
                            allocationCount: 100_000,
                            allocatedBytes: 8_000_000,
                            iterations: 5
                        )
                    ),
                ]
            )
        }

        try HistoryStore.append(rec("2026-11-28T01:00:00Z", 100.0), to: historyURL)
        try HistoryStore.append(rec("2026-11-28T02:00:00Z", 120.0), to: historyURL)

        let loaded = try HistoryStore.load(from: historyURL)
        XCTAssertEqual(loaded.count, 2)

        let summaries = HistoryStore.summarize(records: loaded, machineKey: key)
        XCTAssertEqual(summaries.count, 1)
        XCTAssertEqual(summaries[0].runCount, 2)
        XCTAssertEqual(summaries[0].firstWallP50Ms, 100.0, accuracy: 1e-9)
        XCTAssertEqual(summaries[0].latestWallP50Ms, 120.0, accuracy: 1e-9)
        XCTAssertEqual(summaries[0].wallDriftPercent, 20.0, accuracy: 1e-9)

        let report = HistoryStore.formatReport(summaries: summaries, machineKey: key, sourcePath: historyURL.path)
        XCTAssertTrue(report.contains("reanchor.apply.pdf-1200p.2000"))
        XCTAssertTrue(report.contains("+20.0%"))
    }

    func testFailureReportWritesSummaryAndJSON() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let machine = MachineProfile(hardwareModel: "Mac16,10", memoryGB: 16, osVersion: "26.2", displayScale: 1.0)
        let metrics = BenchMetrics(
            wallP50Ms: 50.0, wallP90Ms: 55.0, wallMinMs: 48.0, wallMaxMs: 56.0, cpuP50Ms: 49.0,
            peakMemoryBytes: 40_000_000, peakMemoryDeltaBytes: 2_000_000,
            allocationCount: 10_000, allocatedBytes: 640_000, iterations: 5
        )
        let result = BenchResult(id: "reanchor.apply.pdf-1200p.50", family: "reanchor.apply", tier: "L", input: "pdf", metrics: metrics)
        let baseline = BaselineEntry(
            family: "reanchor.apply", tier: "L", input: "pdf",
            wallP50Ms: 20.0, wallP90Ms: 22.0, cpuP50Ms: 19.0,
            peakMemoryBytes: 40_000_000, peakMemoryDeltaBytes: 2_000_000,
            allocationCount: 10_000, allocatedBytes: 640_000, iterations: 5
        )
        let outcome = BenchComparator.compare(result: result, baseline: baseline)
        let eval = EvaluatedBenchmark(
            id: result.id,
            initial: result,
            initialOutcome: outcome,
            rerun: result,
            rerunOutcome: outcome,
            passed: false,
            recoveredOnRerun: false
        )

        let outDir = try FailureReportWriter.write(evaluation: eval, machine: machine, baseline: baseline, logRoot: dir)
        let summary = try String(contentsOf: outDir.appendingPathComponent("summary.txt"), encoding: .utf8)
        XCTAssertTrue(summary.contains("reanchor.apply.pdf-1200p.50"))
        XCTAssertTrue(summary.contains("REGRESSION"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outDir.appendingPathComponent("metrics.json").path))
    }
}
