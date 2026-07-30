// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "nusto-mcp",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "nusto-mcp",
            path: "Sources/nusto-mcp"
        ),
    ]
)
