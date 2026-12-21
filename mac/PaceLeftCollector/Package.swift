// swift-tools-version: 6.0
import PackageDescription

// PaceLeft's Mac collector and menu bar app. Reads usage only through the providers' own CLIs: the
// Claude Code status line and `/usage`, the Codex App Server and `grok usage`. It never reads auth files, tokens
// or cookies, and has no server. See docs/mac-app.md. The menu bar app is packaged by scripts/build-app.sh.
let package = Package(
    name: "PaceLeftCollector",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "paceleft-collector", targets: ["paceleft-collector"]),
        .executable(name: "PaceLeftMenuBar", targets: ["PaceLeftMenuBar"]),
        // For mac/PaceLeftMac.xcodeproj, which signs the app with an iCloud entitlement.
        .library(name: "CollectorCore", targets: ["CollectorCore"]),
    ],
    dependencies: [
        .package(path: "../../ios/PaceLeftKit"),
    ],
    targets: [
        .target(name: "CollectorCore", dependencies: [.product(name: "PaceLeftKit", package: "PaceLeftKit")]),
        .executableTarget(name: "paceleft-collector", dependencies: ["CollectorCore"]),
        // Shared/ links ios/Shared/Brand.swift and GaugeRing.swift so the gauges match the iOS app.
        .executableTarget(name: "PaceLeftMenuBar", dependencies: [
            "CollectorCore", .product(name: "PaceLeftKit", package: "PaceLeftKit"),
        ]),
        .testTarget(name: "CollectorCoreTests", dependencies: ["CollectorCore"]),
    ]
)
