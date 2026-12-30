import MusterCore
import SwiftUI

/// The crew's connectors: the MCP servers a teammate can use as tools, and the switch for each.
struct ConnectorsSettings: View {
    @Environment(AppModel.self) private var model
    @State private var showingLibrary = false
    @State private var added: Connector?
    @State private var editing: Connector?
    @State private var justAdded: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("MCP servers your teammates can use as tools. Values stay in your Keychain, and every write or send asks in chat.")
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if model.connectors.isEmpty {
                emptyState
            } else {
                HStack(spacing: 8) {
                    Text("Added")
                        .font(Theme.settingTitle)
                        .foregroundStyle(Theme.text)
                    Spacer(minLength: 8)
                    Button("Add Connector") { showingLibrary = true }
                        .buttonStyle(SecondaryButtonStyle())
                }

                ScrollView {
                    SettingsGroup {
                        ForEach(model.connectors) { connector in
                            if connector.id != model.connectors.first?.id { SettingsHairline() }
                            ConnectorRow(
                                connector: connector,
                                onEdit: { editing = connector },
                                onRemove: { Removal.connector(connector, from: model).ask() }
                            )
                        }
                    }
                    .padding(.bottom, 8)
                }
                .scrollIndicators(.hidden)
            }
        }
        .padding(20)
        .sheet(isPresented: $showingLibrary, onDismiss: openAdded) {
            AddConnectorSheet { connector in added = connector }
        }
        .sheet(item: $editing) { connector in
            ConnectorEditor(
                connector: connector,
                isNew: connector.id == justAdded,
                connectOnOpen: connector.signIn && !model.isSignedIn(connector.id)
            )
        }
    }

    /// A connector the person just added opens straight away, so its token can be pasted.
    private func openAdded() {
        guard let connector = added else { return }
        added = nil
        justAdded = connector.id
        editing = connector
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "puzzlepiece.extension")
                .font(Theme.Glyph.emptyConnectors)
                .foregroundStyle(Theme.tertiary)
            Text("No connectors yet")
                .font(Theme.body)
                .foregroundStyle(Theme.secondary)
            Text("Add a server and give a teammate a tool it can use with an approval card.")
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.tertiary)
                .multilineTextAlignment(.center)
            Button("Add Connector") { showingLibrary = true }
                .buttonStyle(PrimaryButtonStyle())
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - One configured connector

private struct ConnectorRow: View {
    @Environment(AppModel.self) private var model
    let connector: Connector
    let onEdit: () -> Void
    let onRemove: () -> Void
    @State private var hovering = false

    private var teammates: [Agent] {
        model.teammates(using: connector.id)
    }

    private var needsSignIn: Bool {
        connector.signIn && !model.isSignedIn(connector.id)
    }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onEdit) {
                HStack(alignment: .center, spacing: 12) {
                    ConnectorIcon(connector: connector, size: 36)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(connector.name)
                            .font(Theme.settingTitle)
                            .foregroundStyle(connector.enabled ? Theme.text : Theme.secondary)
                            .lineLimit(1)
                        Text(connector.transport.summary)
                            .font(Theme.codeSmall)
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(connector.transport.summary)
                        ConnectorStatusLine(
                            status: model.status(of: connector.id),
                            enabled: connector.enabled,
                            idleText: needsSignIn ? "Sign-in needed" : "Not connected yet"
                        )
                    }

                    Spacer(minLength: 8)

                    if !teammates.isEmpty {
                        HStack(spacing: -4) {
                            ForEach(teammates.prefix(4)) { agent in
                                AgentAvatar(agent: agent, size: 18, gaze: .zero)
                            }
                        }
                    }

                    if needsSignIn {
                        Text("Connect")
                            .font(Theme.control)
                            .foregroundStyle(Theme.text)
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(hovering ? Theme.selected : Theme.hover, in: Capsule())
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.quiet)
            .clickable()

            HStack(spacing: 4) {
                Toggle("", isOn: enabledBinding)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
                    .accessibilityLabel(
                        connector.enabled
                            ? "Turn \(connector.name) off"
                            : "Turn \(connector.name) on"
                    )
                ConnectorMenu(connector: connector, onEdit: onEdit, onRemove: onRemove)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(Theme.hover.opacity(0.6).shown(when: hovering))
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { connector.enabled },
            set: { enabled in
                var updated = connector
                updated.enabled = enabled
                model.updateConnector(updated)
            }
        )
    }
}

/// Test, edit and remove, behind one quiet button.
private struct ConnectorMenu: View {
    @Environment(AppModel.self) private var model
    let connector: Connector
    let onEdit: () -> Void
    let onRemove: () -> Void
    @State private var hovering = false

    var body: some View {
        Menu {
            Button("Test Connection") { Task { await model.testConnector(connector.id) } }
                .disabled(!connector.enabled)
            Button("Edit…", action: onEdit)
            Divider()
            Button("Remove…", role: .destructive, action: onRemove)
        } label: {
            Image(systemName: "ellipsis")
                .font(Theme.Glyph.menuButton)
                .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                .frame(width: 28, height: 28)
                .background(
                    Theme.hover.shown(when: hovering),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.quiet)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .help("Test, edit or remove \(connector.name)")
        .accessibilityLabel("Actions for \(connector.name)")
    }
}

/// One quiet line under an address: idle, starting, how many tools, or what went wrong.
/// Always one line tall, so a row never jumps when the connector changes state.
struct ConnectorStatusLine: View {
    let status: ConnectorStatus
    let enabled: Bool
    var idleText = "Not connected yet"

    var body: some View {
        HStack(spacing: 6) {
            switch status {
            case .idle:
                Circle().fill(Theme.hairlineStrong).frame(width: 6, height: 6)
                Text(enabled ? idleText : "Turned off")
            case .connecting:
                ProgressView().controlSize(.mini)
                Text("Connecting…")
            case let .ready(toolCount):
                Circle().fill(Theme.tint(.sage)).frame(width: 6, height: 6)
                Text(toolCount == 1 ? "1 tool" : "\(toolCount) tools")
            case let .failed(problem):
                Circle().fill(Theme.danger).frame(width: 6, height: 6)
                Text(problem)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(Theme.danger)
                    .help(problem)
            }
        }
        .font(Theme.rowDetail)
        .foregroundStyle(Theme.secondary)
        .frame(height: 18)
    }
}
