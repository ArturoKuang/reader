import Foundation
import XCTest
@testable import Reader

final class MetricsTests: XCTestCase {
    func testLiveModeDoesNotWriteToDiskOrBuffer() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("reader-metrics-live-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let metricsPath = tmpDir.appendingPathComponent("live-metrics.jsonl").path

        var ticks: UInt64 = 1_000_000_000
        let metrics = AppMetrics(
            isTestModeProvider: { false },
            metricsFilePathProvider: { metricsPath },
            nowNs: { ticks },
            nowEpoch: { 1_700_000_000.0 }
        )

        metrics.markProcessStart()
        ticks += 42_000_000
        XCTAssertNil(metrics.completeLaunchIfNeeded(windowTitle: "Welcome"))

        metrics.begin(.save, key: "/tmp/book.pdf", document: "/tmp/book.pdf")
        ticks += 15_000_000
        XCTAssertNil(metrics.end(.save, key: "/tmp/book.pdf"))

        XCTAssertTrue(metrics.recordedMetrics().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: metricsPath))
    }

    func testTestModeRecordsAllNineIntervalsInMemoryAndJSONL() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("reader-metrics-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let metricsPath = tmpDir.appendingPathComponent("metrics.jsonl").path

        var ticks: UInt64 = 10_000_000_000
        let metrics = AppMetrics(
            isTestModeProvider: { true },
            metricsFilePathProvider: { metricsPath },
            nowNs: { ticks },
            nowEpoch: { 1_700_000_123.5 }
        )

        metrics.markProcessStart()
        ticks += 120_000_000
        let launch = metrics.completeLaunchIfNeeded(document: "/tmp/a.pdf", windowTitle: "a.pdf")
        XCTAssertEqual(launch?.name, "launch")
        XCTAssertEqual(launch?.durationMs ?? 0, 120.0, accuracy: 0.01)

        // Cold open + bookText
        metrics.beginOpen(document: "/tmp/a.pdf", fingerprint: "sha256:aaa", kind: "pdf", cacheExists: false, startNs: ticks)
        ticks += 80_000_000
        XCTAssertEqual(metrics.endOpen(document: "/tmp/a.pdf")?.name, "open.cold")
        ticks += 20_000_000
        XCTAssertEqual(metrics.endBookText(document: "/tmp/a.pdf")?.name, "bookText")

        // Warm open (cache hit)
        metrics.beginOpen(document: "/tmp/a.pdf", fingerprint: "sha256:aaa", kind: "pdf", cacheExists: true, startNs: ticks)
        ticks += 30_000_000
        XCTAssertEqual(metrics.endOpen(document: "/tmp/a.pdf")?.name, "open.warm")
        XCTAssertEqual(metrics.endBookText(document: "/tmp/a.pdf")?.name, "bookText")

        for interval in [AppMetricInterval.annotationsPaint, .find, .save, .ttsFirstAudio, .pageTurn] {
            metrics.begin(interval, key: "/tmp/a.pdf", document: "/tmp/a.pdf")
            ticks += 12_500_000
            let rec = metrics.end(interval, key: "/tmp/a.pdf")
            XCTAssertEqual(rec?.name, interval.rawValue)
            XCTAssertEqual(rec?.durationMs ?? 0, 12.5, accuracy: 0.01)
        }

        let recorded = metrics.recordedMetrics()
        XCTAssertEqual(Set(recorded.map(\.name)), Set(AppMetricInterval.allCases.map(\.rawValue)))

        let content = try String(contentsOfFile: metricsPath, encoding: .utf8)
        let lines = content.split(separator: "\n")
        XCTAssertEqual(lines.count, recorded.count)
        let decoder = JSONDecoder()
        let decoded = try lines.map { try decoder.decode(AppMetricRecord.self, from: Data($0.utf8)) }
        XCTAssertEqual(decoded, recorded)
    }
}
