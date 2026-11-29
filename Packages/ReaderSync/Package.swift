// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ReaderSync",
    platforms: [
        .macOS("15.0"),
    ],
    products: [
        .library(name: "ReaderSync", targets: ["ReaderSync"]),
        .executable(name: "ReaderSyncDriver", targets: ["ReaderSyncDriver"]),
    ],
    dependencies: [
        .package(path: "../ReaderCore"),
    ],
    targets: [
        .target(
            name: "ReaderSync",
            dependencies: ["ReaderCore"],
            path: "Sources/ReaderSync",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
            ]
        ),
        .executableTarget(
            name: "ReaderSyncDriver",
            dependencies: ["ReaderSync", "ReaderCore"],
            path: "Sources/ReaderSyncDriver"
        ),
        .testTarget(
            name: "ReaderSyncTests",
            dependencies: ["ReaderSync", "ReaderCore"],
            path: "Tests/ReaderSyncTests"
        ),
    ]
)
