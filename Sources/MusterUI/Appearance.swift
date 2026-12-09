import AppKit
import SwiftUI

/// Light, dark, or whatever macOS is set to. Applied to the whole app at once and remembered.
public enum Appearance: String, CaseIterable, Identifiable, Sendable {
    case system, light, dark

    public static let key = "appearance"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    @MainActor
    public func apply() {
        NSApp.appearance = switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    /// The saved choice, applied; call once at launch.
    @MainActor
    public static func applySaved() {
        (UserDefaults.standard.string(forKey: key).flatMap(Appearance.init(rawValue:)) ?? .system).apply()
    }
}

/// The three-way switch, for Settings and the profile.
struct AppearancePicker: View {
    @AppStorage(Appearance.key) private var appearance: Appearance = .system

    var body: some View {
        Picker("Appearance", selection: $appearance) {
            ForEach(Appearance.allCases) { Text($0.title).tag($0) }
        }
        .labelsHidden()
        .onChange(of: appearance) { appearance.apply() }
    }
}
