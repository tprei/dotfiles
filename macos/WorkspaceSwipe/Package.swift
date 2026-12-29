// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WorkspaceSwipe",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "WorkspaceSwipe"),
        .testTarget(name: "WorkspaceSwipeTests", dependencies: ["WorkspaceSwipe"]),
    ]
)
