// swift-tools-version:6.0
// Spike S4: transport latency (see README.md). No dependencies: the framing comes from
// host/Sources/MLProtocol via symlinks.
import PackageDescription

let package = Package(
    name: "transport-bench",
    platforms: [.macOS(.v15)],   // kSecImportToMemoryOnly
    targets: [
        .executableTarget(name: "transport-bench", path: "Sources/transport-bench"),
    ],
    swiftLanguageModes: [.v5]
)
