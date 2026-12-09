import MusterCore
import SwiftUI

/// The catalog, grouped by what the server is for, plus a way to add anything else.
struct AddConnectorSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let onAdded: (Connector) -> Void
    @State private var query = ""
    @State private var showingCustomForm = false

    private var results: [ConnectorTemplate] { ConnectorCatalog.search(query) }

    var body: some View {
        Group {
            if showingCustomForm {
                CustomConnectorForm(
                    onBack: { showingCustomForm = false },
                    onAdded: onAdded
                )
            } else {
                library
            }
        }
        .frame(width: 520, height: 620)
        .sheetSurface()
    }

    private var library: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Add a connector")
                    .font(Theme.title)
                    .foregroundStyle(Theme.text)
                Text("A server your teammates can use as tools. You can add as many as you like.")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(Theme.Glyph.search)
                    .foregroundStyle(Theme.tertiary)
                TextField("Search connectors", text: $query)
                    .textFieldStyle(.plain)
                    .font(Theme.body)
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous))
            .padding(.horizontal, 20)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    customRow
                    if results.isEmpty {
                        Text("No connectors match “\(query)”.")
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.tertiary)
                            .padding(.vertical, 8)
                    } else {
                        ForEach(ConnectorCategory.allCases, id: \.self) { category in
                            let templates = results.filter { $0.category == category }
                            if !templates.isEmpty {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(category.title)
                                        .font(Theme.chip)
                                        .foregroundStyle(Theme.tertiary)
                                    ForEach(templates) { template in
                                        TemplateRow(template: template) { add(template) }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 12)
            }

            HStack(spacing: 8) {
                Text("Keys stay in your Mac's Keychain.")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.tertiary)
                Spacer(minLength: 8)
                Button("Done", role: .cancel) { dismiss() }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)
        }
    }

    /// Any command or address that is not in the catalog.
    private var customRow: some View {
        Button { showingCustomForm = true } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "wrench.and.screwdriver")
                    .font(Theme.Glyph.service)
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 34, height: 34)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Custom server")
                        .font(Theme.rowTitle)
                        .foregroundStyle(Theme.text)
                    Text("Any command on this Mac or https address you know the details for.")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(Theme.Glyph.listChevron)
                    .foregroundStyle(Theme.tertiary)
                    .padding(.top, 2)
            }
            .padding(12)
            .background(Theme.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityHint("Set up a command or address that is not in the list")
    }

    private func add(_ template: ConnectorTemplate) {
        let connector = model.addConnector(template.makeConnector())
        onAdded(connector)
        dismiss()
    }
}

private struct TemplateRow: View {
    let template: ConnectorTemplate
    let onAdd: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ConnectorIcon(template: template, size: 36)

            VStack(alignment: .leading, spacing: 3) {
                Text(template.name)
                    .font(Theme.rowTitle)
                    .foregroundStyle(Theme.text)
                Text(template.summary)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let note = template.note {
                    Text(note)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            Button("Add", action: onAdd)
                .buttonStyle(SecondaryButtonStyle())
                .help("Add \(template.name)")
        }
        .padding(12)
        .background(Theme.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Custom server

struct CustomConnectorForm: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let onBack: () -> Void
    let onAdded: (Connector) -> Void

    private enum Kind: Hashable { case command, address }

    private struct ExtraValue: Identifiable, Equatable {
        var id = UUID()
        var name = ""
        var value = ""
        var bearer = false
    }

    @State private var name = ""
    @State private var kind: Kind = .command
    @State private var command = ""
    @State private var arguments = ""
    @State private var address = "https://"
    @State private var extras: [ExtraValue] = []

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(Theme.Glyph.back)
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(PressableStyle())
                .help("Back to the catalog")
                .accessibilityLabel("Back to the catalog")

                VStack(alignment: .leading, spacing: 4) {
                    Text("Custom server")
                        .font(Theme.title)
                        .foregroundStyle(Theme.text)
                    Text("A command Muster runs on this Mac, or an https address it posts to.")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text("Internal docs"))
                }

                Section {
                    Picker("Transport", selection: $kind) {
                        Text("Command").tag(Kind.command)
                        Text("Address").tag(Kind.address)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    if kind == .command {
                        TextField("Command", text: $command, prompt: Text("npx"))
                        TextField("Arguments", text: $arguments, prompt: Text("-y @acme/mcp-server"))
                    } else {
                        TextField("Address", text: $address, prompt: Text("https://example.com/mcp"))
                    }
                } header: {
                    Text("Transport")
                } footer: {
                    Text(
                        kind == .command
                            ? "Muster runs this command on your Mac. Arguments are split on spaces; put quotes around one. Tokens go in the values below, never in the command."
                            : "Muster posts JSON-RPC to this address. Only http and https work. Tokens go in the headers below, never in the address."
                    )
                    .formFooter()
                }

                Section {
                    ForEach($extras) { $extra in
                        HStack(spacing: 8) {
                            TextField(
                                "Name", text: $extra.name,
                                prompt: Text(kind == .command ? "VARIABLE" : "Header")
                            )
                            SecureField("Value", text: $extra.value, prompt: Text("Value"))
                            if kind == .address && isAuthorization(extra.name) {
                                Toggle("Bearer", isOn: $extra.bearer)
                                    .toggleStyle(.switch)
                                    .controlSize(.mini)
                                    .labelsHidden()
                                    .help("Send a bare token as a Bearer token.")
                                    .accessibilityLabel("Send as a Bearer token")
                            }
                            Button {
                                extras.removeAll { $0.id == extra.id }
                            } label: {
                                Image(systemName: "minus.circle")
                                    .font(Theme.Glyph.rowAction)
                                    .foregroundStyle(Theme.tertiary)
                                    .frame(width: 28, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(PressableStyle())
                            .help("Remove this value")
                            .accessibilityLabel("Remove this value")
                        }
                    }
                    Button(kind == .command ? "Add environment variable" : "Add header") {
                        extras.append(ExtraValue())
                    }
                } header: {
                    Text(kind == .command ? "Environment variables" : "Headers")
                } footer: {
                    Text("""
                    Optional, saved in your Mac's Keychain. Variable names use letters, digits and \
                    underscores; header names may also use dashes.
                    """)
                    .formFooter()
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            HStack {
                Button("Back") { onBack() }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Add Connector") { add() }
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canAdd)
            }
            .padding(16)
        }
        .onChange(of: kind) { _, _ in extras.removeAll() }
    }

    private var canAdd: Bool {
        guard extrasValid else { return false }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        switch kind {
        case .command:
            return !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .address:
            return url(from: address) != nil
        }
    }

    /// A name the child process or HTTP request will actually accept.
    private var extrasValid: Bool {
        extras.allSatisfy { extra in
            let name = extra.name.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return true }
            return kind == .command
                ? ConnectorTools.isValidEnvironmentName(name)
                : ConnectorTools.isValidHeaderName(name)
        }
    }

    private func isAuthorization(_ header: String) -> Bool {
        header.trimmingCharacters(in: .whitespaces)
            .caseInsensitiveCompare("Authorization") == .orderedSame
    }

    private func url(from text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return nil }
        return url
    }

    private func add() {
        guard canAdd else { return }
        let cleanedName = name.trimmingCharacters(in: .whitespacesAndNewlines)

        let transport: ConnectorTransport
        switch kind {
        case .command:
            transport = .stdio(
                command: command.trimmingCharacters(in: .whitespacesAndNewlines),
                arguments: splitArguments(arguments)
            )
        case .address:
            guard let url = url(from: address) else { return }
            transport = .http(url: url)
        }

        var fields: [ConnectorField] = []
        var savedValues: [(field: ConnectorField, value: String)] = []
        for extra in extras {
            let fieldName = extra.name.trimmingCharacters(in: .whitespaces)
            guard !fieldName.isEmpty else { continue }
            let field = ConnectorField(
                id: fieldName,
                kind: kind == .command ? .environment : .header,
                label: fieldName,
                hint: nil,
                required: false,
                bearer: kind == .address && isAuthorization(fieldName) && extra.bearer
            )
            fields.append(field)
            savedValues.append((field, extra.value))
        }

        let connector = model.addConnector(Connector(
            name: cleanedName,
            symbol: transport.symbol,
            transport: transport,
            fields: fields
        ))
        for entry in savedValues where !entry.value.isEmpty {
            try? model.setConnectorValue(entry.value, for: connector.id, field: entry.field)
        }
        onAdded(connector)
        dismiss()
    }
}

// MARK: - Connector editor
