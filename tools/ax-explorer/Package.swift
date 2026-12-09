// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ax-explorer",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "ax-explorer",
            path: "Sources/ax-explorer"
        )
    ]
)
