// swift-tools-version:5.9
// MACLand Host: Swift package (D101). The menu bar app (App/) and TestApp/ are Xcode projects
// that depend on these libraries.
import PackageDescription

let package = Package(
    name: "MACLandHost",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MLHostCore", targets: ["MLHostCore"]),
        .executable(name: "macland-host", targets: ["macland-host"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-protobuf", from: "1.43.0"),
    ],
    targets: [
        // Generated protocol types (ML-prefixed) + framing and lane scheduler.
        // Proto/ is a symlink to the repo's proto/ folder: the swift-protobuf plugin needs the
        // schemas inside the target (D102).
        .target(
            name: "MLProtocol",
            dependencies: [.product(name: "SwiftProtobuf", package: "swift-protobuf")],
            exclude: ["Proto/README.md"],
            plugins: [.plugin(name: "SwiftProtobufPlugin", package: "swift-protobuf")]
        ),
        .target(name: "MLCapture", dependencies: ["MLProtocol"]),
        .target(name: "MLRouter", dependencies: ["MLProtocol", "MLCapture"]),
        .target(name: "MLServer", dependencies: ["MLProtocol"]),
        .target(name: "MLInput", dependencies: ["MLProtocol"]),
        .target(
            name: "MLHostCore",
            dependencies: ["MLProtocol", "MLCapture", "MLRouter", "MLServer", "MLInput"]
        ),
        .executableTarget(name: "macland-host", dependencies: ["MLHostCore", "MLCapture", "MLProtocol", "MLServer"]),
        .testTarget(name: "MLProtocolTests", dependencies: ["MLProtocol"]),
        .testTarget(name: "MLCaptureTests", dependencies: ["MLCapture", "MLProtocol", .product(name: "SwiftProtobuf", package: "swift-protobuf")]),
        .testTarget(name: "MLServerTests", dependencies: ["MLServer", "MLProtocol"]),
        .testTarget(name: "MLRouterTests", dependencies: ["MLRouter", "MLCapture", "MLProtocol"]),
    ]
)
