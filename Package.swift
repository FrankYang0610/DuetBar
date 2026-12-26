// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "DuetBar",
    platforms: [.macOS(.v27)],
    targets: [
        .executableTarget(name: "DuetBar"),
        .testTarget(name: "DuetBarTests", dependencies: ["DuetBar"])
    ],
    swiftLanguageModes: [.v6]
)
