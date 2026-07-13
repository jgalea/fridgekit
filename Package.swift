// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "FridgeKit",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "FridgeKit",
            targets: ["FridgeKit"]
        ),
        .executable(
            name: "frostprobe",
            targets: ["frostprobe"]
        ),
    ],
    targets: [
        .target(
            name: "FridgeKit",
            resources: [
                .process("Resources"),
            ]
        ),
        .executableTarget(
            name: "frostprobe",
            dependencies: ["FridgeKit"]
        ),
        .testTarget(
            name: "FridgeKitTests",
            dependencies: ["FridgeKit"]
        ),
    ]
)