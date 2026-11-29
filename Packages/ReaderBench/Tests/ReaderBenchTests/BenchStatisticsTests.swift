import CBenchMetrics
import Foundation
import ReaderBenchCore
import XCTest

final class BenchStatisticsTests: XCTestCase {
    func testEmptyAndSingleSample() {
        XCTAssertEqual(BenchStatistics.p50([]), 0)
        XCTAssertEqual(BenchStatistics.p90([]), 0)
        XCTAssertEqual(BenchStatistics.mean([]), 0)

        XCTAssertEqual(BenchStatistics.p50([42.5]), 42.5, accuracy: 1e-9)
        XCTAssertEqual(BenchStatistics.p90([42.5]), 42.5, accuracy: 1e-9)
        XCTAssertEqual(BenchStatistics.mean([42.5]), 42.5, accuracy: 1e-9)
    }

    func testEvenAndOddPercentilesUnsorted() {
        let odd = [50.0, 10.0, 40.0, 20.0, 30.0]
        XCTAssertEqual(BenchStatistics.p50(odd), 30.0, accuracy: 1e-9)
        XCTAssertEqual(BenchStatistics.p90(odd), 46.0, accuracy: 1e-9)

        let even = [4.0, 1.0, 3.0, 2.0]
        XCTAssertEqual(BenchStatistics.p50(even), 2.5, accuracy: 1e-9)
        XCTAssertEqual(BenchStatistics.p90(even), 3.7, accuracy: 1e-9)
    }

    func testTenElementKnownDistribution() {
        let samples = Array((1...10).map(Double.init).reversed())
        XCTAssertEqual(BenchStatistics.p50(samples), 5.5, accuracy: 1e-9)
        XCTAssertEqual(BenchStatistics.p90(samples), 9.1, accuracy: 1e-9)
        XCTAssertEqual(BenchStatistics.percentile(0, of: samples), 1.0, accuracy: 1e-9)
        XCTAssertEqual(BenchStatistics.percentile(100, of: samples), 10.0, accuracy: 1e-9)
    }

    func testRunnerMeasuresWallCpuMemoryAndAllocations() throws {
        let config = BenchRunConfig(warmupIterations: 1, minIterations: 3, maxIterations: 3, maxDurationSeconds: 2.0)
        let metrics = try BenchRunner.measure(config: config) {
            var pointers: [UnsafeMutableRawPointer] = []
            pointers.reserveCapacity(64)
            for _ in 0..<64 {
                if let p = malloc(256) {
                    memset(p, 7, 256)
                    pointers.append(p)
                }
            }
            blackHole(pointers.count)
            for p in pointers {
                free(p)
            }
        }
        XCTAssertEqual(metrics.iterations, 3)
        XCTAssertGreaterThanOrEqual(metrics.wallP50Ms, 0)
        XCTAssertGreaterThanOrEqual(metrics.wallP90Ms, metrics.wallP50Ms)
        XCTAssertGreaterThan(metrics.peakMemoryBytes, 0)
        XCTAssertGreaterThanOrEqual(metrics.allocationCount, 64)
        XCTAssertGreaterThanOrEqual(metrics.allocatedBytes, 64 * 256)
    }
}
