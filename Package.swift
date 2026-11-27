// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Unstuck",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Unstuck", path: "Sources/Unstuck"),
    ]
)
