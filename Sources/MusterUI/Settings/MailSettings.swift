import MusterCore
import SwiftUI

/// The person's own mailboxes for sending drafts: a company address like contacto@example.com.
/// Pick the server from a list (or type it), then the address and password; the password goes
/// to the Keychain. A test sends one email to the address itself.
struct MailSettings: View {
    @Environment(AppModel.self) private var model
    @State private var preset: MailServerPreset = .google
    @State private var address = ""
    @State private var name = ""
    @State private var host = MailServerPreset.google.host
    @State private var port = String(MailServerPreset.google.port)
    @State private var security: MailAccount.Security = .ssl
    @State private var username = ""
    @State private var password = ""
    @State private var status: [UUID: (text: String, ok: Bool)] = [:]
    @State private var testing: UUID?
    @State private var problem: String?

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 22) {
            Text("Send your teammates' email drafts from your own address. You press Send on each one; a teammate never sends by itself.")
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !model.mailAccounts.isEmpty {
                SettingsLabeledGroup("Your mailboxes") {
                    ForEach(model.mailAccounts) { account in
                        if account.id != model.mailAccounts.first?.id { SettingsHairline() }
                        accountRow(account)
                    }
                }
            }

            SettingsLabeledGroup("Add a mailbox", detail: preset.passwordHint) {
                row("Server") {
                    Picker("Server", selection: $preset) {
                        ForEach(MailServerPreset.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                SettingsHairline()
                row("Address") { field("contacto@example.com", text: $address) }
                SettingsHairline()
                row("Sign as") { field("Your name or your company's", text: $name) }
                SettingsHairline()
                row("Password") {
                    SecureField("Password", text: $password, prompt: Text("Kept in your Keychain"))
                        .textFieldStyle(.plain)
                        .font(Theme.body)
                        .multilineTextAlignment(.trailing)
                        .labelsHidden()
                }
                if preset == .custom {
                    SettingsHairline()
                    row("SMTP server") { field("smtp.example.com", text: $host) }
                    SettingsHairline()
                    row("Port") { field("465", text: $port).frame(width: 80) }
                    SettingsHairline()
                    row("Security") {
                        Picker("Security", selection: $security) {
                            ForEach(MailAccount.Security.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    SettingsHairline()
                    row("Login") { field("Same as the address", text: $username) }
                }
                SettingsHairline()
                HStack {
                    Text(problem ?? "")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.danger)
                        .lineLimit(2)
                    Spacer()
                    Button("Save mailbox", action: save)
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(!address.contains("@") || password.isEmpty || (preset == .custom && host.isEmpty))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .padding(20)
        }
        // The port settles the security: 587 is STARTTLS, 465 is SSL/TLS.
        .onChange(of: port) { _, port in
            if port == "587" || port == "25" { security = .startTLS }
            if port == "465" { security = .ssl }
        }
        .onChange(of: preset) { _, preset in
            // Another server starts empty: the last preset's host would look like a suggestion.
            guard preset != .custom else {
                host = ""
                port = "465"
                security = .ssl
                return
            }
            host = preset.host
            port = String(preset.port)
            security = preset.security
        }
        .onChange(of: address) { _, address in
            if let guess = MailServerPreset.guess(for: address), preset != guess { preset = guess }
        }
    }

    private func accountRow(_ account: MailAccount) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "envelope")
                .font(Theme.Glyph.mailAccount)
                .foregroundStyle(Theme.secondary)
                .frame(width: 28, height: 28)
                .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(account.name.isEmpty ? account.address : "\(account.name) <\(account.address)>")
                    .font(Theme.settingTitle)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                let line = status[account.id]
                Text(line?.text ?? "\(account.host):\(account.port) · \(account.security.title)")
                    .font(Theme.rowDetail)
                    .foregroundStyle(line.map { $0.ok ? Theme.tint(.sage) : Theme.danger } ?? Theme.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            ZStack {
                if testing == account.id { ProgressView().controlSize(.small) }
                Button("Send test") { test(account) }
                    .buttonStyle(SecondaryButtonStyle())
                    .opacity(testing == account.id ? 0 : 1)
                    .disabled(testing == account.id)
            }
            .fixedSize()
            Button("Remove") { model.deleteMailAccount(account.id) }
                .buttonStyle(SecondaryButtonStyle())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func row<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(Theme.settingTitle)
                .foregroundStyle(Theme.text)
            Spacer(minLength: 12)
            control()
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 44)
    }

    private func field(_ prompt: String, text: Binding<String>) -> some View {
        TextField(prompt, text: text, prompt: Text(prompt))
            .textFieldStyle(.plain)
            .font(Theme.body)
            .multilineTextAlignment(.trailing)
            .labelsHidden()
    }

    private func save() {
        problem = nil
        let account = MailAccount(
            address: address, name: name, host: host, port: Int(port) ?? 0, security: security,
            username: username.trimmingCharacters(in: .whitespaces).isEmpty ? nil : username
        )
        do {
            let saved = try model.saveMailAccount(account, password: password)
            password = ""
            test(saved)
        } catch {
            problem = error.localizedDescription
        }
    }

    private func test(_ account: MailAccount) {
        testing = account.id
        status[account.id] = nil
        Task {
            let failure = await model.sendTestMail(account.id)
            testing = nil
            status[account.id] = failure.map { ($0, false) } ?? ("Sent a test to \(account.address). Check your inbox.", true)
        }
    }
}
