// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "PulseBar",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "PulseBar", path: "Sources/PulseBar")
    ]
)
