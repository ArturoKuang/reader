// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ReaderE2E",
    platforms: [
        .macOS("15.0"),
    ],
    products: [
        .executable(name: "reader-flow", targets: ["reader-flow"]),
        .library(name: "ReaderE2ECore", targets: ["ReaderE2ECore"]),
    ],
    dependencies: [
        .package(path: "../ReaderCore"),
        .package(url: "https://github.com/jpsim/Yams.git", from: "5.1.3"),
    ],
    targets: [
        .target(
            name: "ReaderE2ECore",
            dependencies: [
                .product(name: "ReaderCore", package: "ReaderCore"),
                .product(name: "Yams", package: "Yams"),
            ],
            path: "Sources/ReaderE2ECore"
        ),
        .executableTarget(
            name: "reader-flow",
            dependencies: ["ReaderE2ECore"],
            path: "Sources/reader-flow"
        ),
        .testTarget(
            name: "ReaderE2ETests",
            dependencies: [
                "ReaderE2ECore",
                .product(name: "ReaderCore", package: "ReaderCore"),
            ],
            path: "Tests/ReaderE2ETests"
        ),
    ]
)
