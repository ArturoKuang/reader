// swift-tools-version: 5.9
import PackageDescription

// Test-only helpers shared by the corpus generator, app integration tests, reader-flow, and
// ReaderBench: the corpus manifest types, path resolution, and book hashing. Foundation (and
// CryptoKit for SHA-256) only, so any test target can import it without pulling in ReaderCore.
let package = Package(
    name: "ReaderTestSupport",
    platforms: [
        .macOS("15.0"),
    ],
    products: [
        .library(name: "ReaderTestSupport", targets: ["ReaderTestSupport"]),
    ],
    targets: [
        .target(name: "ReaderTestSupport", path: "Sources/ReaderTestSupport"),
        .testTarget(
            name: "ReaderTestSupportTests",
            dependencies: ["ReaderTestSupport"],
            path: "Tests/ReaderTestSupportTests"
        ),
    ]
)
