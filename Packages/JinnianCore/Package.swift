// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "JinnianCore",
    products: [
        .library(name: "JinnianCore", targets: ["JinnianCore"])
    ],
    targets: [
        .target(name: "JinnianCore"),
        .testTarget(
            name: "JinnianCoreTests",
            dependencies: ["JinnianCore"],
            resources: [.copy("Fixtures/weeks.json")]
        )
    ]
)
