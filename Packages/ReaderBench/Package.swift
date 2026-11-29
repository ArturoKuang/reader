// swift-tools-version: 5.9
import PackageDescription

// Performance benchmarks and regression engine (testing spec §7.8 / C8).
// Kept in a separate SwiftPM package so ReaderCore remains Foundation-only
// while benchmarks can use PDFKit and ReaderTestSupport.
let package = Package(
    name: "ReaderBench",
    platforms: [
        .macOS("15.0"),
    ],
    products: [
        .library(name: "ReaderBenchCore", targets: ["ReaderBenchCore"]),
        .executable(name: "reader-bench", targets: ["ReaderBench"]),
    ],
    dependencies: [
        .package(path: "../ReaderCore"),
        .package(path: "../ReaderSync"),
        .package(path: "../ReaderTestSupport"),
    ],
    targets: [
        .target(
            name: "CBenchMetrics",
            path: "Sources/CBenchMetrics",
            publicHeadersPath: "include"
        ),
        .target(
            name: "ReaderBenchCore",
            dependencies: ["CBenchMetrics"],
            path: "Sources/ReaderBenchCore"
        ),
        .executableTarget(
            name: "ReaderBench",
            dependencies: [
                "ReaderBenchCore",
                "ReaderCore",
                "ReaderSync",
                "ReaderTestSupport",
            ],
            path: "Sources/ReaderBench"
        ),
        .testTarget(
            name: "ReaderBenchTests",
            dependencies: [
                "ReaderBenchCore",
                "CBenchMetrics",
            ],
            path: "Tests/ReaderBenchTests"
        ),
    ]
)
