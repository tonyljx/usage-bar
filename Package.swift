// swift-tools-version:5.10
import PackageDescription

let package = Package(
  name: "UsageBar",
  platforms: [.macOS(.v14)],
  targets: [
    .executableTarget(
      name: "UsageBar",
      path: "Sources/UsageBar",
      resources: [.copy("Resources/Fonts"), .copy("Resources/Icons")]
    ),
    .testTarget(name: "UsageBarTests", dependencies: ["UsageBar"]),
  ]
)
