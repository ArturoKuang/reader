import Foundation
import ReaderBenchCore
import XCTest

final class SourceMapAndMachineTests: XCTestCase {
    func testMachineKeyFormattingAndParsing() {
        let mini = MachineProfile(
            hardwareModel: "Mac16,10",
            memoryGB: 16,
            osVersion: "26.2",
            displayScale: 1.0,
            logicalCPUs: 10
        )
        XCTAssertEqual(mini.key, "Mac16,10-16GB-macOS26.2-scale1")
        XCTAssertEqual(mini.baselineRelativePath, "perf/baselines/Mac16,10-16GB-macOS26.2-scale1.json")

        let parsed = MachineProfile.parse(key: mini.key)
        XCTAssertEqual(parsed?.hardwareModel, "Mac16,10")
        XCTAssertEqual(parsed?.memoryGB, 16)
        XCTAssertEqual(parsed?.osVersion, "26.2")
        XCTAssertEqual(parsed?.displayScale, 1.0)

        let retina = MachineProfile(hardwareModel: "MacBookPro-M4", memoryGB: 32, osVersion: "15.4", displayScale: 2.0)
        XCTAssertEqual(retina.key, "MacBookPro-M4-32GB-macOS15.4-scale2")
        let parsedRetina = MachineProfile.parse(key: retina.key)
        XCTAssertEqual(parsedRetina?.hardwareModel, "MacBookPro-M4")
        XCTAssertEqual(parsedRetina?.memoryGB, 32)
        XCTAssertEqual(parsedRetina?.displayScale, 2.0)

        XCTAssertNil(MachineProfile.parse(key: "invalid"))
        XCTAssertNil(MachineProfile.parse(key: "Mac16,10-0GB-macOS26.2-scale1"))
        XCTAssertNil(MachineProfile.parse(key: "Mac16,10-16GB-linux26.2-scale1"))
        XCTAssertNil(MachineProfile.parse(key: "Mac16,10-16GB-macOS26-scale1"))
    }

    func testMachineKeyEnvironmentOverride() {
        let profile = MachineProfile.current(environment: [
            "READER_BENCH_MACHINE_KEY": "Mac15,3-8GB-macOS15.2-scale2",
        ])
        XCTAssertEqual(profile.key, "Mac15,3-8GB-macOS15.2-scale2")
    }

    func testSourceMapSelectsTargetedBenchmarks() {
        XCTAssertEqual(
            BenchmarkSourceMap.families(for: ["Packages/ReaderCore/Sources/ReaderCore/Reanchor.swift"]),
            [.reanchorApply]
        )
        XCTAssertEqual(
            BenchmarkSourceMap.families(for: ["Packages/ReaderCore/Sources/ReaderCore/TTSTextPlanner.swift"]),
            [.ttsPlan]
        )
        XCTAssertEqual(
            BenchmarkSourceMap.families(for: ["Packages/ReaderCore/Sources/ReaderCore/LaTeXMathRenderer.swift"]),
            [.markdownRender, .latexRender]
        )
        XCTAssertEqual(
            BenchmarkSourceMap.families(for: ["Packages/ReaderCore/Sources/ReaderCore/VaultSync.swift"]),
            [.vaultSync]
        )
        XCTAssertEqual(
            BenchmarkSourceMap.families(for: ["Packages/ReaderSync/Sources/ReaderSync/SyncStore.swift"]),
            [.syncOutbox]
        )
        XCTAssertEqual(
            BenchmarkSourceMap.families(for: ["Packages/ReaderBench/Sources/ReaderBench/main.swift"]),
            BenchmarkFamily.allCases
        )
        XCTAssertEqual(
            BenchmarkSourceMap.families(for: ["perf/baselines/Mac16,10-16GB-macOS26.2-scale1.json"]),
            BenchmarkFamily.allCases
        )
        XCTAssertEqual(
            BenchmarkSourceMap.families(for: ["README.md", "AGENTS.md"]),
            []
        )
    }
}
