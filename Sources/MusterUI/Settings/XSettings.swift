import MusterCore
import SwiftUI

/// Connects the person's X (Twitter) API v2 credentials for reading posts, monitoring accounts,
/// and publishing approved draft cards directly from Muster. Secrets go strictly to the Keychain.
struct XSettings: View {
    @Environment(AppModel.self) private var model

    @State private var handle = ""
    @State private var apiKey = ""
    @State private var apiSecret = ""
    @State private var accessToken = ""
    @State private var accessSecret = ""
    @State private var bearerToken = ""
    @State private var verifying = false
    @State private var status: (text: String, ok: Bool)?

    private var hasAnyInput: Bool {
        !bearerToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (!apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !apiSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !accessSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Research X posts and publish approved drafts in one click.")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let account = model.xAccount {
                    SettingsLabeledGroup("Connected account") {
                        connectedRow(account)
                    }
                }

                SettingsLabeledGroup(
                    "OAuth 1.0a (read & post)",
                    detail: "From developer.x.com with Read and write enabled. Stored in Keychain."
                ) {
                    row("Handle") {
                        TextField("Handle", text: $handle, prompt: Text("@yourhandle (auto-filled on verify)"))
                            .textFieldStyle(.plain)
                            .font(Theme.body)
                            .multilineTextAlignment(.trailing)
                            .labelsHidden()
                    }
                    SettingsHairline()
                    secretRow("API Key", text: $apiKey, prompt: model.hasXPostAccess ? "Saved in Keychain" : "Consumer Key")
                    SettingsHairline()
                    secretRow("API Secret", text: $apiSecret, prompt: model.hasXPostAccess ? "Saved in Keychain" : "Consumer Secret")
                    SettingsHairline()
                    secretRow("Access Token", text: $accessToken, prompt: model.hasXPostAccess ? "Saved in Keychain" : "User Access Token")
                    SettingsHairline()
                    secretRow("Access Secret", text: $accessSecret, prompt: model.hasXPostAccess ? "Saved in Keychain" : "User Access Token Secret")
                }

                SettingsLabeledGroup(
                    "Bearer Token (optional)",
                    detail: "Used for read-only search and timelines when set."
                ) {
                    secretRow("Bearer Token", text: $bearerToken, prompt: model.xCredentials.hasBearer ? "Saved in Keychain" : "Optional app-only read token")
                    SettingsHairline()
                    HStack(spacing: 10) {
                        if let status {
                            Text(status.text)
                                .font(Theme.rowDetail)
                                .foregroundStyle(status.ok ? Theme.tint(.sage) : Theme.danger)
                                .lineLimit(2)
                        }
                        Spacer()
                        Button(action: saveAndVerify) {
                            ZStack {
                                if verifying { ProgressView().controlSize(.small) }
                                Text("Save & Verify").opacity(verifying ? 0 : 1)
                            }
                        }
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(verifying || (!hasAnyInput && model.xAccount == nil))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
            .padding(20)
        }
        .onAppear {
            if handle.isEmpty, let existing = model.xAccount?.handle, !existing.isEmpty {
                handle = "@\(existing)"
            }
        }
    }

    private func connectedRow(_ account: XAccount) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.canvas)
                    .frame(width: 28, height: 28)
                if let mark = BrandImages.image(for: "x") {
                    Image(nsImage: mark)
                        .resizable()
                        .renderingMode(.template)
                        .aspectRatio(contentMode: .fit)
                        .foregroundStyle(Theme.text)
                        .frame(width: 14, height: 14)
                } else {
                    Text("X")
                        .font(Theme.cardTitle)
                        .foregroundStyle(Theme.text)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                let title = account.handle.isEmpty
                    ? (account.isVerified ? "X API Verified" : "X API (needs verification)")
                    : "@\(account.handle)"
                Text(account.displayName.map { "\($0) (\(title))" } ?? title)
                    .font(Theme.settingTitle)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    capabilityBadge(label: "Read", active: account.canRead)
                    capabilityBadge(label: account.isVerified ? "Post" : "Post (verify first)", active: model.hasXPostAccess)
                }
            }

            Spacer(minLength: 8)

            ZStack {
                if verifying { ProgressView().controlSize(.small) }
                Button("Verify") { verifyOnly() }
                    .buttonStyle(SecondaryButtonStyle())
                    .opacity(verifying ? 0 : 1)
                    .disabled(verifying)
            }
            .fixedSize()

            Button("Disconnect…") { Removal.xAccount(from: model).ask() }
                .buttonStyle(SecondaryButtonStyle())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func capabilityBadge(label: String, active: Bool) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(active ? Theme.tint(.sage) : Theme.tertiary.opacity(0.4))
                .frame(width: 5.5, height: 5.5)
            Text(label)
                .font(Theme.caption)
                .foregroundStyle(active ? Theme.secondary : Theme.tertiary)
        }
    }

    private func row<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(Theme.settingTitle)
                .foregroundStyle(Theme.text)
                .frame(width: 112, alignment: .leading)
            control()
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 42)
    }

    private func secretRow(_ label: String, text: Binding<String>, prompt: String) -> some View {
        row(label) {
            SecureField(label, text: text, prompt: Text(prompt))
                .textFieldStyle(.plain)
                .font(Theme.body)
                .multilineTextAlignment(.trailing)
                .labelsHidden()
        }
    }

    private func saveAndVerify() {
        status = nil
        do {
            _ = try model.saveXCredentials(
                bearerToken: bearerToken.isEmpty ? nil : bearerToken,
                apiKey: apiKey.isEmpty ? nil : apiKey,
                apiSecret: apiSecret.isEmpty ? nil : apiSecret,
                accessToken: accessToken.isEmpty ? nil : accessToken,
                accessSecret: accessSecret.isEmpty ? nil : accessSecret,
                handle: handle.isEmpty ? nil : handle
            )
            apiKey = ""
            apiSecret = ""
            accessToken = ""
            accessSecret = ""
            bearerToken = ""
            verifyOnly()
        } catch {
            status = (error.localizedDescription, false)
        }
    }

    private func verifyOnly() {
        verifying = true
        status = nil
        Task {
            let result = await model.verifyXAccount()
            verifying = false
            switch result {
            case let .success(account):
                if !account.handle.isEmpty { handle = "@\(account.handle)" }
                let label = account.handle.isEmpty ? "Connected to X API." : "Connected as @\(account.handle)."
                status = (label, true)
            case let .failure(error):
                status = ("Saved keys, but verification failed: \(error.localizedDescription)", false)
            }
        }
    }
}
