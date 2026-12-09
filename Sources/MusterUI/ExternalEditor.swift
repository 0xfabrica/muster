import AppKit
import Foundation

/// Code editors installed on this Mac, detected by bundle identifier so file links and project
/// menus can offer one-click "Open in Cursor / VS Code / Zed / Xcode".
enum ExternalEditor: String, CaseIterable, Identifiable {
    case cursor
    case vscode
    case zed
    case xcode

    var id: String { rawValue }

    var name: String {
        switch self {
        case .cursor: "Cursor"
        case .vscode: "VS Code"
        case .zed: "Zed"
        case .xcode: "Xcode"
        }
    }

    var bundleIdentifier: String {
        switch self {
        case .cursor: "com.todesktop.230313mzl4w4u92"
        case .vscode: "com.microsoft.VSCode"
        case .zed: "dev.zed.Zed"
        case .xcode: "com.apple.dt.Xcode"
        }
    }

    @MainActor
    var applicationURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
    }

    @MainActor
    static var installed: [ExternalEditor] {
        allCases.filter { $0.applicationURL != nil }
    }

    @MainActor
    func open(_ target: URL) {
        guard let appURL = applicationURL else {
            NSWorkspace.shared.open(target)
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([target], withApplicationAt: appURL, configuration: configuration)
    }
}
