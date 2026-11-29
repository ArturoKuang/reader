// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ReaderCorpus",
    platforms: [.macOS("15.0")],
    dependencies: [
        .package(path: "../../Packages/ReaderCore"),
        .package(path: "../../Packages/ReaderTestSupport"),
    ],
    targets: [
        .executableTarget(
            name: "ReaderCorpus",
            dependencies: [
                .product(name: "ReaderCore", package: "ReaderCore"),
                .product(name: "ReaderTestSupport", package: "ReaderTestSupport"),
            ]
        ),
    ]
)
