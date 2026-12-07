// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ReaderSync",
    platforms: [
        .macOS("15.0"),
    ],
    products: [
        .library(name: "ReaderSecrets", targets: ["ReaderSecrets"]),
        .library(name: "ReaderSync", targets: ["ReaderSync"]),
        .executable(name: "ReaderSyncDriver", targets: ["ReaderSyncDriver"]),
    ],
    dependencies: [
        .package(path: "../ReaderCore"),
    ],
    targets: [
        .target(
            name: "ReaderSecrets",
            dependencies: [],
            path: "Sources/ReaderSecrets"
        ),
        .target(
            name: "ReaderSync",
            dependencies: ["ReaderCore", "ReaderSecrets"],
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
            dependencies: ["ReaderSync", "ReaderSecrets", "ReaderCore"],
            path: "Tests/ReaderSyncTests"
        ),
    ]
)
