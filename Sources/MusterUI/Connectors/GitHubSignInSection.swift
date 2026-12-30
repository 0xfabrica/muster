import AppKit
import MusterCore
import SwiftUI

/// GitHub without a token to copy: the person's own OAuth app (Device Flow on), its Client ID
/// pasted once, then a short code entered at github.com/login/device.
struct GitHubSignInSection: View {
    @Environment(AppModel.self) private var model
    let connectorID: UUID
    let onSignedIn: () -> Void
    @AppStorage("githubOAuthClientID") private var clientID = ""
    @State private var showsSteps = false

    /// GitHub's form, field by field.
    private static let fields: [(String, String)] = [
        ("Application name", "Muster (anything you will recognize)"),
        ("Homepage URL", "http://127.0.0.1"),
        ("Description", "Optional"),
        ("Redirect URI", "http://127.0.0.1 (GitHub asks for one; the device code does not use it)"),
        ("Enable Device Flow", "Tick it. This is what lets Muster sign in with a code."),
        ("Expire user access tokens", "Untick it, so the token keeps working: Muster does not renew GitHub tokens yet."),
        ("Then", "Register application, copy the Client ID it shows. No client secret is needed."),
    ]
    @State private var code: GitHubDeviceFlow.Code?
    @State private var working = false
    @State private var result: (text: String, ok: Bool)?
    @State private var task: Task<Void, Never>?

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: "Once: create an OAuth app of your own on GitHub and paste its Client ID here. Muster ships none, so nobody else signs in through yours.")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                DisclosureGroup(isExpanded: $showsSteps) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Self.fields, id: \.0) { field, value in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(field)
                                    .font(Theme.rowDetail.weight(.medium))
                                    .foregroundStyle(Theme.text)
                                    .frame(width: 150, alignment: .leading)
                                Text(verbatim: value)
                                    .font(Theme.rowDetail)
                                    .foregroundStyle(Theme.secondary)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    Text("What to fill in on GitHub")
                        .font(Theme.rowDetail.weight(.medium))
                        .foregroundStyle(Theme.secondary)
                }
                HStack(spacing: 8) {
                    Button {
                        NSWorkspace.shared.open(URL(string: "https://github.com/settings/applications/new")!)
                    } label: {
                        Label("New OAuth app", systemImage: "arrow.up.forward")
                    }
                    .buttonStyle(.pill)
                    TextField("Client ID", text: $clientID, prompt: Text("Client ID, like Ov23li…"))
                        .labelsHidden()
                        .textFieldStyle(.plain)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .frame(maxWidth: .infinity)
                        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairlineStrong, lineWidth: 1))
                }
                if let code {
                    HStack(spacing: 12) {
                        CopyableCode(code: code.userCode)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Enter this code on GitHub").font(Theme.rowTitle)
                            Text("Copied. Muster waits until you approve.").font(Theme.rowDetail).foregroundStyle(Theme.secondary)
                        }
                        Spacer()
                        ProgressView().controlSize(.small)
                    }
                    .padding(10)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .transition(.opacity.combined(with: .offset(y: 4)))
                }
                HStack {
                    if let result {
                        Label(result.text, systemImage: result.ok ? "checkmark.circle.fill" : "exclamationmark.circle")
                            .font(Theme.rowDetail)
                            .foregroundStyle(result.ok ? Theme.tint(.sage) : Theme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if working {
                        Button("Cancel") { task?.cancel() }.buttonStyle(SecondaryButtonStyle())
                    } else {
                        Button("Sign In with GitHub", action: signIn)
                            .buttonStyle(PrimaryButtonStyle())
                            .disabled(clientID.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .padding(.vertical, 4)
            .animation(Theme.settle, value: code)
            .onDisappear { task?.cancel() }
        } header: {
            Text("Sign In")
        } footer: {
            Text("Your own app: Muster ships no GitHub client. The token goes to the Keychain; you can still paste a token below instead.")
                .formFooter()
        }
    }

    private func signIn() {
        working = true
        result = nil
        task = Task {
            let problem = await model.signInToGitHub(connectorID: connectorID, clientID: clientID) { code in
                await MainActor.run {
                    self.code = code
                    Pasteboard.copy(code.userCode)
                    NSWorkspace.shared.open(code.verificationURL)
                }
            }
            code = nil
            working = false
            result = problem.map { ($0, false) } ?? ("Signed in. GitHub is ready.", true)
            if problem == nil { onSignedIn() }
        }
    }
}

/// A short code to type somewhere else. One click copies it, and says so where the pointer is.
private struct CopyableCode: View {
    let code: String
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        Button {
            Pasteboard.copy(code)
            copied = true
        } label: {
            HStack(spacing: 8) {
                Text(code)
                    .font(Theme.deviceCode)
                    .foregroundStyle(Theme.text)
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(Theme.Glyph.copy)
                    .foregroundStyle(copied ? Theme.tint(.sage) : Theme.secondary)
                    .contentTransition(.symbolEffect(.replace))
                    .opacity(hovering || copied ? 1 : 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Theme.hover.shown(when: hovering), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .animation(Theme.quick, value: copied)
        .settles($copied, to: false, after: 1.6)
        .clickable()
        .help(copied ? "Copied" : "Copy the code")
        .accessibilityLabel("Copy code \(code)")
    }
}
