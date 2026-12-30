import AppKit
import MusterCore
import SwiftUI

/// Edit one connector: what it is, the values it needs, and what it offers.
/// Public so `MusterSnapshot` can render the sheet without opening Settings.
public struct ConnectorEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var connector: Connector
    @State private var values: [String: String] = [:]
    /// The address and stdio arguments are edited as plain text and parsed on save so typing never snaps back.
    @State private var addressDraft = ""
    @State private var argumentsDraft = ""
    @State private var loaded = false
    /// Who may use it, applied on Save with everything else.
    @State private var users: Set<UUID> = []
    /// A sign-in in progress in the browser, and what went wrong with the last one.
    @State private var signingIn: Task<Void, Never>?
    @State private var signInProblem: String?
    /// A custom address whose server turned out to sign in through the browser.
    @State private var offersSignIn = false

    /// Just added from the catalog: nobody uses it yet.
    private let isNew: Bool
    /// Opened from a "Connect" button: go to the service's page right away.
    private let connectOnOpen: Bool

    public init(connector: Connector, isNew: Bool = false, connectOnOpen: Bool = false) {
        _connector = State(initialValue: connector)
        self.isNew = isNew
        self.connectOnOpen = connectOnOpen
    }

    private var status: ConnectorStatus { model.status(of: connector.id) }
    private var tools: [MCPTool] { model.tools(of: connector.id) }

    public var body: some View {
        VStack(spacing: 0) {
            header

            Form {
                Section {
                    TextField("Name", text: $connector.name, prompt: Text("GitHub"))
                }

                Section {
                    if case .stdio = connector.transport {
                        TextField("Command", text: commandText, prompt: Text("npx"))
                        TextField("Arguments", text: $argumentsDraft, prompt: Text("-y @acme/mcp-server"))
                    } else {
                        TextField("Address", text: $addressDraft, prompt: Text("https://example.com/mcp"))
                    }
                    Toggle("Use this connector", isOn: $connector.enabled)
                } header: {
                    Text("Transport")
                } footer: {
                    Text(transportFooter)
                        .formFooter()
                }

                if connector.signIn {
                    Section {
                        AccountRow(
                            name: connector.name,
                            signedIn: model.isSignedIn(connector.id),
                            waiting: signingIn != nil,
                            problem: signInProblem,
                            onConnect: connect,
                            onCancel: { signingIn?.cancel() },
                            onDisconnect: { model.signOut(connector.id) }
                        )
                    } header: {
                        Text("Account")
                    } footer: {
                        Text("Connect opens \(connector.name.isEmpty ? "the service" : connector.name)'s own page in your browser. Muster keeps the access it grants in your Keychain and renews it on its own.")
                            .formFooter()
                    }
                } else if offersSignIn {
                    Section {
                        HStack(spacing: 10) {
                            Image(systemName: "person.badge.key")
                                .foregroundStyle(Theme.secondary)
                            Text("This server signs in through the browser.")
                                .font(Theme.rowDetail)
                                .foregroundStyle(Theme.text)
                            Spacer()
                            Button("Use Sign-In") {
                                connector.signIn = true
                                connect()
                            }
                        }
                    }
                }

                if connector.templateID == "github" {
                    GitHubSignInSection(connectorID: connector.id) {
                        // The token is in the Keychain now; keep Save from writing the old field back.
                        for field in connector.fields {
                            values[key(field)] = model.connectorValue(for: connector.id, field: field)
                        }
                    }
                }

                if !connector.fields.isEmpty {
                    Section {
                        ForEach(connector.fields) { field in
                            ConnectorValueRow(
                                field: field,
                                text: valueBinding(field),
                                saved: !(values[key(field)] ?? "").isEmpty
                            )
                        }
                    } header: {
                        Text("Values")
                    } footer: {
                        Text("Values are kept in your Mac's Keychain, never in the crew's state file.")
                            .formFooter()
                    }
                }

                if !model.agents.isEmpty {
                    Section {
                        ForEach(model.agents) { agent in
                            Toggle(isOn: userBinding(agent.id)) {
                                HStack(spacing: 10) {
                                    AgentAvatar(agent: agent, size: 22, gaze: .zero)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(agent.name)
                                            .font(Theme.rowTitle)
                                            .foregroundStyle(Theme.text)
                                        if !agent.role.isEmpty {
                                            Text(agent.role)
                                                .font(Theme.rowDetail)
                                                .foregroundStyle(Theme.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                }
                            }
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        }
                    } header: {
                        HStack {
                            Text("Teammates")
                            Spacer()
                            Button(users.count == model.agents.count ? "None" : "All") {
                                users = users.count == model.agents.count ? [] : Set(model.agents.map(\.id))
                            }
                            .buttonStyle(TextLinkStyle(color: Theme.secondary))
                        }
                    } footer: {
                        Text("Added once for the crew, switched on per teammate. Each teammate's editor has the same switch, plus trust for read-only tools.")
                            .formFooter()
                    }
                }

                Section {
                    HStack(spacing: 10) {
                        Button(status == .connecting ? "Testing…" : "Test Connection") { test() }
                            .disabled(status == .connecting || !canSave)
                        Spacer(minLength: 8)
                    }
                    ConnectorStatusLine(status: status, enabled: connector.enabled, idleText: "Not tested yet")
                } header: {
                    Text("Connection")
                } footer: {
                    Text("Muster starts a connector when a teammate first needs a tool from it, not before.")
                        .formFooter()
                }

                if status.isReady, !tools.isEmpty {
                    Section("Tools") {
                        ForEach(tools) { tool in
                            ToolRow(tool: tool)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            footer
        }
        .frame(width: 520, height: 640)
        .sheetSurface()
        .environment(\.avatarsStill, true)
        .onAppear {
            loadValues()
            lookForSignIn()
            // Added from the library a moment ago: go straight to the service's page.
            if isNew || connectOnOpen, connector.signIn, !model.isSignedIn(connector.id), signingIn == nil { connect() }
        }
        .onDisappear { signingIn?.cancel() }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            ConnectorIcon(connector: connector, size: 40)

            VStack(alignment: .leading, spacing: 3) {
                Text(connector.name.isEmpty ? "Unnamed connector" : connector.name)
                    .font(Theme.title)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Image(systemName: connector.transport.symbol)
                        .font(Theme.Glyph.meta)
                    Text(connector.transport.summary)
                        .font(Theme.codeSmall)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .foregroundStyle(Theme.secondary)
                .help(connector.transport.summary)
            }

            Spacer(minLength: 8)
        }
        .padding(.horizontal, 22)
        .padding(.top, 20)
        .padding(.bottom, 10)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button("Remove…", role: .destructive) {
                Removal.connector(connector, from: model) { dismiss() }.ask()
            }
            .buttonStyle(SecondaryButtonStyle())
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }
                .buttonStyle(SecondaryButtonStyle())
                .keyboardShortcut(.cancelAction)
            Button("Save") {
                persist()
                dismiss()
            }
            .buttonStyle(PrimaryButtonStyle())
            .keyboardShortcut(.defaultAction)
            .disabled(!canSave)
        }
        .padding(16)
    }

    private var transportFooter: String {
        switch connector.transport {
        case .stdio:
            "Muster runs this command on your Mac. Arguments are split on spaces; put quotes around one."
        case .http:
            "Muster posts JSON-RPC to this address. Only http and https work."
        }
    }

    private var canSave: Bool {
        guard !connector.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        switch connector.transport {
        case let .stdio(command, _):
            return !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .http:
            return addressURL != nil
        }
    }

    private var addressURL: URL? {
        guard let url = URL(string: addressDraft.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "")
        else { return nil }
        return url
    }

    private var commandText: Binding<String> {
        Binding(
            get: {
                if case let .stdio(command, _) = connector.transport { return command }
                return ""
            },
            set: { newValue in
                guard case let .stdio(_, arguments) = connector.transport else { return }
                connector.transport = .stdio(command: newValue, arguments: arguments)
            }
        )
    }

    private func key(_ field: ConnectorField) -> String {
        "\(field.kind.rawValue).\(field.id)"
    }

    private func valueBinding(_ field: ConnectorField) -> Binding<String> {
        Binding(
            get: { values[key(field)] ?? "" },
            set: { values[key(field)] = $0 }
        )
    }

    private func loadValues() {
        guard !loaded else { return }
        loaded = true
        switch connector.transport {
        case let .http(url): addressDraft = url.absoluteString
        case let .stdio(_, arguments): argumentsDraft = argumentsLine(arguments)
        }
        for field in connector.fields {
            values[key(field)] = model.connectorValue(for: connector.id, field: field)
        }
        users = Set(model.teammates(using: connector.id).map(\.id))
        // A connector just added starts with the teammate the person is talking to.
        if isNew, users.isEmpty, let selected = model.selectedAgentID { users = [selected] }
    }

    private func userBinding(_ id: UUID) -> Binding<Bool> {
        Binding(
            get: { users.contains(id) },
            set: { isOn in
                if isOn { users.insert(id) } else { users.remove(id) }
            }
        )
    }

    /// Saves the connector, who may use it, and any value that changed since it was last written.
    private func persist() {
        switch connector.transport {
        case .http:
            if let url = addressURL { connector.transport = .http(url: url) }
        case let .stdio(command, _):
            connector.transport = .stdio(command: command, arguments: splitArguments(argumentsDraft))
        }
        model.updateConnector(connector)
        if users != Set(model.teammates(using: connector.id).map(\.id)) {
            model.setTeammates(users, using: connector.id)
        }
        for field in connector.fields {
            let stored = model.connectorValue(for: connector.id, field: field)
            let typed = values[key(field)] ?? ""
            guard typed != stored else { continue }
            try? model.setConnectorValue(typed.isEmpty ? nil : typed, for: connector.id, field: field)
        }
    }

    private func test() {
        persist()
        Task { await model.testConnector(connector.id) }
    }

    /// Saves, opens the service's page in the browser, waits for the person, then tests.
    private func connect() {
        persist()
        signInProblem = nil
        let id = connector.id
        signingIn = Task {
            let problem = await model.signIn(id) { page in
                Task { @MainActor in NSWorkspace.shared.open(page) }
            }
            signingIn = nil
            signInProblem = problem
            if problem == nil {
                _ = await model.testConnector(id)
                // Bring Muster back in front of the browser tab.
                NSApp.activate()
            }
        }
    }

    /// A custom https address with no values may be a server that signs in.
    private func lookForSignIn() {
        guard !connector.signIn, connector.fields.isEmpty, case .http = connector.transport else { return }
        let id = connector.id
        Task { offersSignIn = await model.serverSignsIn(id) }
    }
}

/// Where a signed-in connector stands, and the one button that changes it.
/// Always the same height, so the form never jumps between states.
private struct AccountRow: View {
    let name: String
    let signedIn: Bool
    let waiting: Bool
    let problem: String?
    let onConnect: () -> Void
    let onCancel: () -> Void
    let onDisconnect: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if waiting {
                    ProgressView().controlSize(.small)
                } else {
                    Circle()
                        .fill(signedIn ? Theme.tint(.sage) : problem != nil ? Theme.danger : Theme.hairlineStrong)
                        .frame(width: 8, height: 8)
                }
            }
            .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(waiting ? "Waiting for you in the browser…" : signedIn ? "Connected" : "Not connected")
                    .font(Theme.rowTitle)
                    .foregroundStyle(Theme.text)
                Text(problem ?? (waiting ? "Approve Muster on \(name)'s page, then come back." : signedIn ? "Renewed automatically." : "Nothing is shared until you approve it."))
                    .font(Theme.rowDetail)
                    .foregroundStyle(problem == nil ? Theme.secondary : Theme.danger)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)

            if waiting {
                Button("Cancel", action: onCancel)
            } else if signedIn {
                Button("Disconnect", action: onDisconnect)
            } else {
                Button("Connect with \(name)", action: onConnect)
                    .buttonStyle(.borderedProminent)
            }
        }
        .frame(minHeight: 44)
    }
}

/// One secret a connector needs, with a hint and a dot once it is in the Keychain.
private struct ConnectorValueRow: View {
    let field: ConnectorField
    @Binding var text: String
    let saved: Bool
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(field.label)
                    .font(Theme.rowTitle)
                    .foregroundStyle(Theme.text)
                if field.required {
                    Text("Required")
                        .font(Theme.meta)
                        .foregroundStyle(Theme.tertiary)
                }
                Spacer(minLength: 8)
                // Always laid out, shown when a value exists, so the field never reflows.
                HStack(spacing: 4) {
                    Circle().fill(Theme.tint(.sage)).frame(width: 6, height: 6)
                    Text("Saved")
                        .font(Theme.meta)
                        .foregroundStyle(Theme.tertiary)
                }
                .opacity(saved ? 1 : 0)
                .accessibilityHidden(!saved)
            }
            // A box you can see, the full width of the row: a bare field here showed only a caret
            // at the far end, and nobody could find where to paste.
            SecureField(field.label, text: $text, prompt: Text(saved ? "Saved. Paste a new one to replace it" : "Paste it here"))
                .labelsHidden()
                .textFieldStyle(.plain)
                .font(Theme.body)
                .focused($focused)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(focused ? Theme.focusRing : Theme.hairlineStrong, lineWidth: 1)
                }
                .animation(Theme.quick, value: focused)
            if let hint = field.hint {
                Text(hint)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

/// One tool a running connector offers: what it is, and whether it may run without a card.
private struct ToolRow: View {
    let tool: MCPTool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(tool.title ?? tool.name)
                    .font(Theme.rowTitle)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if tool.isReadOnly {
                    Text("Read-only")
                        .font(Theme.meta)
                        .foregroundStyle(Theme.tint(.sage))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Theme.tint(.sage).opacity(0.12), in: Capsule())
                }
            }
            if !tool.summary.isEmpty {
                Text(tool.summary)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(2)
            }
            if tool.title != nil {
                Text(tool.name)
                    .font(Theme.codeCaption)
                    .foregroundStyle(Theme.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Arguments

/// Splits an arguments line the way a shell does for simple quoting: spaces separate,
/// double quotes keep one argument together.
func splitArguments(_ line: String) -> [String] {
    var arguments: [String] = []
    var current = ""
    var quoted = false
    for character in line {
        if character == "\"" {
            quoted.toggle()
            continue
        }
        if character == " ", !quoted {
            if !current.isEmpty {
                arguments.append(current)
                current = ""
            }
            continue
        }
        current.append(character)
    }
    if !current.isEmpty { arguments.append(current) }
    return arguments
}

/// The arguments as one editable line, quoting the ones that contain spaces.
private func argumentsLine(_ arguments: [String]) -> String {
    arguments
        .map { $0.contains(" ") ? "\"\($0)\"" : $0 }
        .joined(separator: " ")
}
