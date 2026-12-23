// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "JinnianCore",
  // App 使用的 Apple 部署基线。Windows 仍使用同一套源码和测试。
  platforms: [.iOS(.v17), .macOS(.v14)],
  products: [
    .library(name: "JinnianCore", targets: ["JinnianCore"])
  ],
  targets: [
    .target(name: "JinnianCore"),
    .testTarget(
      name: "JinnianCoreTests",
      dependencies: ["JinnianCore"],
      resources: [.copy("Fixtures/weeks.json")]
    ),
  ]
)
