// swift-tools-version: 6.2
import PackageDescription

// The engine is one target on every system. What needs a window or an Apple framework is macOS only, and
// Muster Server is the engine without them (ADR 0078).
var products: [Product] = [
    .library(name: "MusterCore", targets: ["MusterCore"]),
    .executable(name: "muster-server", targets: ["MusterServer"]),
]

// Engine tests about something only a Mac has: its screen, voice, Keychain, pictures, coding tools and SSH.
#if os(macOS)
let needAMac: [String] = []
#else
let needAMac = [
    "ChatGPTPlanTests.swift",
    "DesktopGuidanceTests.swift",
    "DesktopInstallerTests.swift",
    "FullLiveDriveAuditTests.swift",
    "ImageMakerTests.swift",
    "KeychainSecretStoreTests.swift",
    "LocalBrainTests.swift",
    "MusterFullLiveDriveTests.swift",
    "MusterLiveTests.swift",
    "NativeAXTests.swift",
    "OtherAppsIntegrationTests.swift",
    "PictureTests.swift",
    "PushToTalkTests.swift",
    "RemotePromiseTests.swift",
    "RemoteSSHTests.swift",
    "RemoteWorkflowTests.swift",
    "Review26Tests.swift",
    "Review26bTests.swift",
    "SkydiveLiveFlowTests.swift",
]
#endif

var targets: [Target] = [
    // Domain, providers, storage and AppModel. No SwiftUI here, so it stays testable.
    .target(name: "MusterCore"),
    // Muster Server's command line. The server itself is in MusterCore/Server, where it can be tested.
    .executableTarget(name: "MusterServer", dependencies: ["MusterCore"]),
    // Runs on every system the engine does.
    .testTarget(name: "MusterServerTests", dependencies: ["MusterCore"]),
    .testTarget(name: "MusterCoreTests", dependencies: ["MusterCore"], exclude: needAMac),
]

#if os(macOS)
products += [
    .executable(name: "Muster", targets: ["Muster"]),
]
targets += [
    // Every view and the design tokens.
    .target(name: "MusterUI", dependencies: ["MusterCore"]),
    // The macOS app: scenes, menus, window setup.
    .executableTarget(name: "Muster", dependencies: ["MusterCore", "MusterUI"]),
    // Renders the real UI with demo data to PNG, for design review and the README.
    .executableTarget(name: "MusterSnapshot", dependencies: ["MusterCore", "MusterUI"]),
    // Only what needs AppKit itself, such as how Drive's own events are told apart.
    .testTarget(name: "MusterUITests", dependencies: ["MusterCore", "MusterUI"]),
]
#endif

let package = Package(name: "Muster", platforms: [.macOS(.v14)], products: products, targets: targets)
