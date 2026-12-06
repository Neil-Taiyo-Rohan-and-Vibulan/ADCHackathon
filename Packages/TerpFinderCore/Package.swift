// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "TerpFinderCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "TerpFinderCore", targets: ["TerpFinderCore"]),
    ],
    targets: [
        .target(
            name: "TerpFinderCore",
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "TerpFinderCoreTests",
            dependencies: ["TerpFinderCore"]
        ),
    ]
)
