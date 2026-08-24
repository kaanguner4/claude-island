// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ClaudeIsland",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "claude-island", targets: ["ClaudeIsland"])
    ],
    targets: [
        .executableTarget(name: "ClaudeIsland")
    ]
)
