// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BikeSyncCore", platforms: [.macOS(.v14)],
    targets: [
        .target(name: "BikeSyncCore", path: "Core"),
        .testTarget(name: "BikeSyncTests", dependencies: ["BikeSyncCore"], path: "Tests")
    ]
)
