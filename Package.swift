// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Muster",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Muster", targets: ["Muster"]),
        .library(name: "MusterCore", targets: ["MusterCore"]),
    ],
    targets: [
        // Domain, providers, storage and AppModel. No SwiftUI here, so it stays testable.
        .target(name: "MusterCore"),
        // Every view and the design tokens.
        .target(name: "MusterUI", dependencies: ["MusterCore"]),
        // The macOS app: scenes, menus, window setup.
        .executableTarget(name: "Muster", dependencies: ["MusterCore", "MusterUI"]),
        // Renders the real UI with demo data to PNG, for design review and the README.
        .executableTarget(name: "MusterSnapshot", dependencies: ["MusterCore", "MusterUI"]),
        .testTarget(name: "MusterCoreTests", dependencies: ["MusterCore"]),
        // Only what needs AppKit itself, such as how Drive's own events are told apart.
        .testTarget(name: "MusterUITests", dependencies: ["MusterCore", "MusterUI"]),
    ]
)
