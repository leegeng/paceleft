// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PaceLeftKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "PaceLeftKit", targets: ["PaceLeftKit"]),
    ],
    targets: [
        .target(name: "PaceLeftKit"),
        .testTarget(name: "PaceLeftKitTests", dependencies: ["PaceLeftKit"]),
    ]
)
