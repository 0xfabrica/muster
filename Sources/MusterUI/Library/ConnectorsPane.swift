import AppKit
import MusterCore
import SwiftUI

struct ConnectorsPane: View {
    @Environment(AppModel.self) private var model
    let query: String
    @State private var editing: Connector?
    @State private var justAdded: UUID?
    @State private var showingCustomForm = false
    @State private var added: Connector?

    private var needle: String { query.trimmingCharacters(in: .whitespaces) }

    private var visibleConnectors: [Connector] {
        guard !needle.isEmpty else { return model.connectors }
        return model.connectors.filter { $0.name.localizedCaseInsensitiveContains(needle) }
    }

    private var daytonaSummary: String {
        guard model.hasDaytonaAPIKey else { return "Connect a project for teammate computers" }
        let active = model.daytonaComputers.count
        if active > 0 {
            return active == 1 ? "Connected · 1 computer active" : "Connected · \(active) computers active"
        }
        let enabled = model.agents.filter(\.daytonaEnabled).count
        if enabled > 0 {
            return enabled == 1 ? "Connected · 1 teammate enabled" : "Connected · \(enabled) teammates enabled"
        }
        return "Connected · ready for teammates"
    }

    var body: some View {
        let results = ConnectorCatalog.search(query)
        let upcoming = ConnectorCatalog.searchUpcoming(query)
        TileGrid {
            if !visibleConnectors.isEmpty {
                GridSection("Added") {
                    ForEach(visibleConnectors) { connector in
                        AddedTile(connector: connector) { editing = connector }
                    }
                }
            }

            if needle.isEmpty || "daytona cloud computer".localizedCaseInsensitiveContains(needle) {
                GridSection("Cloud computers") {
                    Button {
                        NotificationCenter.default.post(
                            name: .musterShowSettings, object: nil,
                            userInfo: ["tab": SettingsView.Tab.daytona.rawValue]
                        )
                    } label: {
                        Tile(title: "Daytona") {
                            Image(systemName: model.hasDaytonaAPIKey ? "cloud.fill" : "cloud")
                                .font(Theme.Glyph.brand(40))
                                .foregroundStyle(model.hasDaytonaAPIKey ? Theme.tint(.sage) : Theme.secondary)
                                .frame(width: 40, height: 40)
                                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        } detail: {
                            Text(daytonaSummary)
                                .font(Theme.rowDetail)
                                .foregroundStyle(Theme.secondary)
                                .lineLimit(1)
                        } trailing: {
                            PillLabel(text: model.hasDaytonaAPIKey ? "Configure" : "Connect")
                        }
                    }
                    .buttonStyle(PressableStyle())
                    .help("Open Daytona cloud computer settings")
                    .accessibilityLabel(model.hasDaytonaAPIKey ? "Configure Daytona cloud computers" : "Connect Daytona cloud computers")
                }
            }

            // Apps already on this Mac: switched on here, no keys, macOS asks for access.
            let macApps = MacApp.allCases.filter { needle.isEmpty || "\($0.name) \($0.summary) apple mac".localizedCaseInsensitiveContains(needle) }
            if !macApps.isEmpty {
                GridSection("On this Mac") {
                    ForEach(macApps) { MacAppTile(app: $0) }
                }
            }

            ForEach(ConnectorCategory.allCases, id: \.self) { category in
                let templates = results.filter { $0.category == category }
                let soon = upcoming.filter { $0.category == category }
                if !templates.isEmpty || !soon.isEmpty {
                    GridSection(category.title) {
                        ForEach(templates) { template in
                            CatalogTile(
                                template: template,
                                added: model.connectors.first { $0.templateID == template.id },
                                onAdd: { add(template) },
                                onOpen: { editing = $0 }
                            )
                        }
                        ForEach(soon) { UpcomingTile(connector: $0) }
                    }
                }
            }

            GridSection("Anything else") {
                CustomTile { showingCustomForm = true }
            }

            if visibleConnectors.isEmpty && results.isEmpty && upcoming.isEmpty && !needle.isEmpty {
                Text("Nothing matches “\(needle)”. A custom server can reach anything else.")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.tertiary)
            }

            Text("Values stay in your Mac's Keychain. Every write or send asks you first.")
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.tertiary)
        }
        .sheet(item: $editing) { connector in
            ConnectorEditor(
                connector: connector,
                isNew: connector.id == justAdded,
                connectOnOpen: connector.signIn && !model.isSignedIn(connector.id)
            )
        }
        .sheet(isPresented: $showingCustomForm, onDismiss: openAdded) {
            CustomConnectorForm(onBack: { showingCustomForm = false }, onAdded: { added = $0 })
                .frame(width: 520, height: 620)
                .background(Theme.canvas)
        }
    }

    /// A template becomes a connector right away and opens, so its token can be pasted.
    private func add(_ template: ConnectorTemplate) {
        let connector = model.addConnector(template.makeConnector())
        justAdded = connector.id
        editing = connector
    }

    private func openAdded() {
        guard let connector = added else { return }
        added = nil
        justAdded = connector.id
        editing = connector
    }
}

// MARK: - Tiles

private struct AddedTile: View {
    @Environment(AppModel.self) private var model
    let connector: Connector
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            Tile(title: connector.name, dimmed: !connector.enabled) {
                ConnectorIcon(connector: connector)
            } detail: {
                if connector.signIn && !model.isSignedIn(connector.id) {
                    Text("Not connected yet")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                        .frame(height: 18)
                } else {
                    ConnectorStatusLine(
                        status: model.status(of: connector.id),
                        enabled: connector.enabled,
                        idleText: usedBy(model.teammates(using: connector.id))
                    )
                }
            } trailing: {
                PillLabel(text: connector.signIn && !model.isSignedIn(connector.id) ? "Connect" : "Edit")
            }
        }
        .buttonStyle(PressableStyle())
        .help("Edit \(connector.name)")
    }
}

private struct CatalogTile: View {
    let template: ConnectorTemplate
    let added: Connector?
    let onAdd: () -> Void
    let onOpen: (Connector) -> Void

    var body: some View {
        Button {
            if let added { onOpen(added) } else { onAdd() }
        } label: {
            Tile(title: template.name) {
                ConnectorIcon(template: template)
            } detail: {
                Text(template.summary)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } trailing: {
                if added != nil {
                    AddedLabel()
                } else {
                    PillLabel(text: template.signIn ? "Connect" : "Add")
                }
            }
        }
        .buttonStyle(PressableStyle())
        .help(template.note ?? template.summary)
        .accessibilityLabel(added == nil ? "\(template.signIn ? "Connect" : "Add") \(template.name)" : "\(template.name), added")
    }
}

/// One of Apple's apps on this Mac as a connector: its own icon, read from the Mac, and a
/// switch in the tile. Turning it on asks macOS for access; reading needs nothing more, and
/// adding an event or a reminder still asks in the chat.
private struct MacAppTile: View {
    @Environment(AppModel.self) private var model
    let app: MacApp
    @State private var pending = false

    private var isOn: Bool { model.isMacAppOn(app) }
    private var denied: Bool { model.macAppAccess[app] == .denied }

    var body: some View {
        Button(action: toggle) {
            Tile(title: app.name) {
                MacAppIcon(app: app)
            } detail: {
                Text(denied ? "Blocked in System Settings ▸ Privacy" : app.summary)
                    .font(Theme.rowDetail)
                    .foregroundStyle(denied ? Theme.tint(.amber) : Theme.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } trailing: {
                ZStack {
                    if pending { ProgressView().controlSize(.small) }
                    Group {
                        if isOn { AddedLabel(text: "On") } else { PillLabel(text: "Turn on") }
                    }
                    .opacity(pending ? 0 : 1)
                }
            }
        }
        .buttonStyle(PressableStyle())
        .disabled(pending)
        .help(isOn ? "Click to turn \(app.name) off for every teammate." : "Lets teammates use \(app.name). macOS asks you once.")
        .accessibilityLabel(isOn ? "\(app.name), on" : "Turn on \(app.name)")
        .animation(Theme.settle, value: isOn)
        .animation(Theme.quick, value: pending)
    }

    private func toggle() {
        if denied {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy")!)
            return
        }
        pending = true
        Task {
            _ = await model.setMacApp(app, on: !isOn)
            pending = false
        }
    }
}

/// The app's own icon from this Mac, on the same 40 pt footprint as connector marks; the SF
/// Symbol if the app is not where macOS keeps it.
private struct MacAppIcon: View {
    let app: MacApp

    private static let paths: [MacApp: String] = [
        .calendar: "/System/Applications/Calendar.app",
        .reminders: "/System/Applications/Reminders.app",
        .contacts: "/System/Applications/Contacts.app",
    ]

    var body: some View {
        if let path = Self.paths[app], FileManager.default.fileExists(atPath: path) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                .resizable()
                .interpolation(.high)
                .frame(width: 44, height: 44)
                .frame(width: 40, height: 40)
                .accessibilityHidden(true)
        } else {
            ConnectorIcon(brand: nil, symbol: app.symbol)
        }
    }
}

/// A service that needs a browser sign-in: listed so people know it is coming, not clickable.
private struct UpcomingTile: View {
    let connector: UpcomingConnector

    var body: some View {
        Tile(title: connector.name, dimmed: true, interactive: false) {
            ConnectorIcon(upcoming: connector)
                .opacity(0.6)
        } detail: {
            Text(connector.summary)
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.tertiary)
                .lineLimit(1)
        } trailing: {
            Text("Soon")
                .font(Theme.control)
                .foregroundStyle(Theme.tertiary)
                .frame(minWidth: 56, minHeight: 28)
        }
        .help("\(connector.name) needs a browser sign-in, which Muster does not do yet.")
        .accessibilityLabel("\(connector.name), coming soon")
    }
}

private struct CustomTile: View {
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            Tile(title: "Custom server") {
                ConnectorIcon(brand: nil, symbol: "wrench.and.screwdriver")
            } detail: {
                Text("A command on this Mac or an https address")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
            } trailing: {
                PillLabel(text: "Set up")
            }
        }
        .buttonStyle(PressableStyle())
    }
}

/// Opens the import sheet, which says what Muster can read before asking for a file.
struct ImportTile: View {
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            Tile(title: "Import teammates") {
                ConnectorIcon(brand: nil, symbol: "square.and.arrow.down")
            } detail: {
                Text("From another Mac, or agents written in Markdown")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
            } trailing: {
                PillLabel(text: "Import")
            }
        }
        .buttonStyle(PressableStyle())
    }
}
