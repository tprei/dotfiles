// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "UsageBar",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(path: "../../ios/OmpUsage/Feed"),
    ],
    targets: [
        .executableTarget(name: "UsageBar", dependencies: ["Feed"]),
        .testTarget(name: "UsageBarTests", dependencies: ["UsageBar", "Feed"]),
    ]
)
