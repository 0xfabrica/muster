import MusterCore
import SwiftUI

/// Remote workspaces: folders on the person's own machines where a teammate can work (ADR 0076). Each
/// is set up in order: the server, Muster's key on it, its fingerprint compared, and then connected.
struct RemoteSettings: View {
    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var root = ""
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                ForEach(model.remoteWorkspaces) { RemoteWorkspaceGroup(workspace: $0) }
                SettingsLabeledGroup(
                    "Add a remote workspace",
                    detail: "A folder on a Linux machine of yours, held in a container. Use a machine that runs nothing you depend on."
                ) {
                    SettingsFieldRow(title: "Name") { TextField("Box", text: $name) }
                    SettingsHairline()
                    SettingsFieldRow(title: "Folder there") { TextField("/workspace", text: $root).font(Theme.codeFont) }
                    SettingsHairline()
                    HStack(spacing: 8) {
                        Text(problem ?? " ")
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button("Add", action: add)
                            .buttonStyle(PrimaryButtonStyle())
                            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || root.isEmpty)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
    }

    private func add() {
        do {
            try model.addRemoteWorkspace(name: name.trimmingCharacters(in: .whitespaces), root: root.trimmingCharacters(in: .whitespaces))
            (name, root, problem) = ("", "", nil)
        } catch { problem = error.localizedDescription }
    }
}

private struct RemoteWorkspaceGroup: View {
    @Environment(AppModel.self) private var model
    let workspace: RemoteWorkspace
    @State private var host = ""
    @State private var port = ""
    @State private var user = ""
    /// Read from the server and not trusted yet, with the address it was read from.
    @State private var offered: (key: RemoteHostKey, endpoint: RemoteEndpoint)?
    @State private var problem: String?
    @State private var busy = false
    @State private var copied = false
    @State private var confirming: Confirmation?

    private enum Confirmation: String, Identifiable {
        case remove, revoke, rotate
        var id: String { rawValue }
    }

    private var status: RemoteStatus { model.remoteStatus(of: workspace.id) }
    private var isShut: Bool { workspace.keyToForget == .removed }
    private var shownProblem: String? {
        if let problem = problem ?? model.remoteKeyProblems[workspace.id] { return problem }
        if case let .lost(why) = status { return why }
        return isShut ? RemoteError.keyNotForgotten.localizedDescription : nil
    }

    var body: some View {
        SettingsLabeledGroup(workspace.name, detail: workspace.root) {
            if !isShut {
                server
                SettingsHairline()
                key
                SettingsHairline()
                fingerprint
                SettingsHairline()
            }
            actions
        }
        .onAppear(perform: fill)
        .onChange(of: workspace.endpoint) { fill() }
        .confirmationDialog(question, isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), titleVisibility: .visible) {
            Button(confirming == .rotate ? "Make New Key" : confirming == .revoke ? "Revoke Key" : "Remove", role: .destructive, action: confirmed)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Teammates working there stop. The old public line stays on the server until you take it off.")
        }
        .settles($copied, to: false, after: 1.4)
    }

    private var question: String {
        switch confirming {
        case .rotate: "Make a new key for \(workspace.name)?"
        case .revoke: "Revoke this Mac's key for \(workspace.name)?"
        default: "Remove \(workspace.name) from Muster?"
        }
    }

    private var server: some View {
        HStack(spacing: 8) {
            Text("Server").font(Theme.rowTitle).foregroundStyle(Theme.text).frame(width: 90, alignment: .leading)
            field("box.example.com", text: $host, label: "Server address")
            field("2222", text: $port, label: "Port").frame(width: 60)
            field("muster", text: $user, label: "User").frame(width: 90)
            Button("Save") {
                attempt { try model.setRemoteEndpoint(RemoteEndpoint(host: host, port: Int(port) ?? 0, user: user), for: workspace.id) }
            }
            .buttonStyle(SecondaryButtonStyle())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func field(_ prompt: String, text: Binding<String>, label: String) -> some View {
        TextField(prompt, text: text)
            .textFieldStyle(.plain)
            .font(Theme.codeSmall)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityLabel(label)
    }

    private var key: some View {
        row("Muster's key") {
            Text(workspace.publicKey ?? "Save the server to make one.")
                .font(workspace.publicKey == nil ? Theme.rowDetail : Theme.codeSmall)
                .foregroundStyle(Theme.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help("Add this line to the workspace's authorized_keys. The private half stays in your Keychain")
        } buttons: {
            Button(copied ? "Copied" : "Copy") {
                Pasteboard.copy(workspace.publicKey ?? "")
                copied = true
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(workspace.publicKey == nil)
        }
    }

    private var fingerprint: some View {
        row("Fingerprint") {
            VStack(alignment: .leading, spacing: 2) {
                Text(offered?.key.fingerprint ?? workspace.hostKey?.fingerprint ?? "Not trusted yet")
                    .font(Theme.codeSmall)
                    .foregroundStyle(Theme.text)
                    .textSelection(.enabled)
                Text(offered != nil ? "Is this what ssh-keygen -l shows on the machine itself?" : workspace.hostKey != nil ? "Trusted. Any other is refused." : "Read it, then compare it on the machine.")
                    .font(Theme.smallDetail)
                    .foregroundStyle(offered == nil ? Theme.tertiary : Theme.tint(.amber))
            }
        } buttons: {
            if let offered {
                Button("No") { self.offered = nil }.buttonStyle(SecondaryButtonStyle())
                Button("It Matches") {
                    attempt { try model.trustRemoteHostKey(offered.key, at: offered.endpoint, for: workspace.id) }
                    self.offered = nil
                }
                .buttonStyle(PrimaryButtonStyle())
            } else {
                Button("Read") { read() }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(workspace.endpoint == nil || busy)
            }
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                RemoteStatusLabel(status: status)
                Spacer(minLength: 8)
                if !isShut {
                    Menu("Key") {
                        Button("Make a New Key…") { confirming = .rotate }
                        Button("Revoke…") { confirming = .revoke }.disabled(workspace.publicKey == nil && workspace.keyToForget == nil)
                    }
                    .menuStyle(.button)
                    .buttonStyle(SecondaryButtonStyle())
                    .fixedSize()
                    .disabled(workspace.endpoint == nil)
                }
                Button(isShut ? "Try Again" : "Remove…") {
                    if isShut { model.removeRemoteWorkspace(workspace.id) } else { confirming = .remove }
                }
                .buttonStyle(SecondaryButtonStyle())
                if !isShut {
                    if status == .connected {
                        Button("Disconnect") { model.disconnectRemoteWorkspace(workspace.id) }.buttonStyle(SecondaryButtonStyle())
                    } else {
                        Button("Connect") {
                            busy = true
                            problem = nil
                            Task {
                                try? await model.connectRemoteWorkspace(workspace.id)
                                busy = false
                            }
                        }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(busy || workspace.hostKey == nil || workspace.publicKey == nil)
                    }
                }
            }
            Text(shownProblem ?? " ")
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.danger)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func row(_ title: String, @ViewBuilder content: () -> some View, @ViewBuilder buttons: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text(title).font(Theme.rowTitle).foregroundStyle(Theme.text).frame(width: 90, alignment: .leading)
            content().frame(maxWidth: .infinity, alignment: .leading)
            buttons()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func fill() {
        host = workspace.endpoint?.host ?? ""
        port = workspace.endpoint.map { String($0.port) } ?? ""
        user = workspace.endpoint?.user ?? ""
        offered = nil
    }

    private func read() {
        guard let endpoint = workspace.endpoint else { return }
        busy = true
        problem = nil
        Task {
            do { offered = (try await model.readRemoteHostKey(for: workspace.id), endpoint) } catch { problem = error.localizedDescription }
            busy = false
        }
    }

    private func attempt(_ change: () throws -> Void) {
        problem = nil
        do { try change() } catch { problem = error.localizedDescription }
    }

    private func confirmed() {
        switch confirming {
        case .rotate: attempt { try model.rotateRemoteKey(for: workspace.id) }
        case .revoke: attempt { try model.revokeRemoteKey(for: workspace.id) }
        case .remove: model.removeRemoteWorkspace(workspace.id)
        case nil: break
        }
        confirming = nil
    }
}
