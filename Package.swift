// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "ReviewBar",
    platforms: [.macOS(.v13)], // MenuBarExtra needs macOS 13+
    targets: [
        .target(name: "ReviewBarCore", path: "Sources/ReviewBarCore"),
        .executableTarget(
            name: "ReviewBar",
            dependencies: ["ReviewBarCore"],
            path: "Sources/ReviewBar"
        ),
        .testTarget(
            name: "ReviewBarCoreTests",
            dependencies: ["ReviewBarCore"],
            path: "Tests/ReviewBarCoreTests",
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v5]
)
