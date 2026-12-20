// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Flit",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .library(
            name: "FlitCore",
            targets: ["FlitCore"]
        ),
        .executable(
            name: "Flit",
            targets: ["Flit"]
        )
    ],
    targets: [
        .target(
            name: "FlitCore",
            path: "Sources/FlitCore"
        ),
        .executableTarget(
            name: "Flit",
            dependencies: ["FlitCore"],
            path: "Sources/Flit",
            resources: [
                .copy("Resources")
            ]
        ),
        .testTarget(
            name: "FlitCoreTests",
            dependencies: ["FlitCore"],
            path: "Tests/FlitCoreTests"
        )
    ],
    swiftLanguageModes: [.v6]
)
