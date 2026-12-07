// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ReaderCore",
    platforms: [
        .macOS("15.0"),
    ],
    products: [
        .library(name: "ReaderCore", targets: ["ReaderCore"]),
    ],
    targets: [
        .systemLibrary(
            name: "CZLIB",
            path: "Sources/CZLIB",
            providers: [
                .apt(["zlib1g-dev"]),
                .brew(["zlib"]),
            ]
        ),
        .target(
            name: "ReaderModels",
            dependencies: [],
            path: "Sources/ReaderModels"
        ),
        .target(
            name: "ReaderFormats",
            dependencies: ["ReaderModels", "CZLIB"],
            path: "Sources/ReaderFormats"
        ),
        .target(
            name: "ReaderStorage",
            dependencies: ["ReaderModels", "ReaderFormats"],
            path: "Sources/ReaderStorage"
        ),
        .target(
            name: "ReaderAI",
            dependencies: ["ReaderModels", "ReaderStorage"],
            path: "Sources/ReaderAI"
        ),
        .target(
            name: "ReaderTTS",
            dependencies: ["ReaderModels", "ReaderFormats"],
            path: "Sources/ReaderTTS"
        ),
        .target(
            name: "ReaderUpdater",
            dependencies: ["ReaderModels"],
            path: "Sources/ReaderUpdater"
        ),
        .target(
            name: "ReaderCore",
            dependencies: [
                "ReaderModels",
                "ReaderFormats",
                "ReaderStorage",
                "ReaderAI",
                "ReaderTTS",
                "ReaderUpdater",
            ],
            path: "Sources/ReaderCore"
        ),
        .testTarget(
            name: "ReaderCoreTests",
            dependencies: [
                "ReaderCore",
                "ReaderModels",
                "ReaderFormats",
                "ReaderStorage",
                "ReaderAI",
                "ReaderTTS",
                "ReaderUpdater",
                "CZLIB",
            ],
            path: "Tests/ReaderCoreTests"
        ),
    ]
)
