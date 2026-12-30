import AppKit
import MusterCore
import SwiftUI

/// Calendar, Reminders and Contacts. Each stays off until the person switches it on, which asks
/// macOS the first time. Reading is then free; adding still asks in the chat.
struct GoogleSettings: View {
    @Environment(AppModel.self) private var model
    @State private var clientID = ""
    @State private var secret = ""
    @State private var showsGuide = false

    private var accounts: [GoogleAccount] { model.googleAccounts }
    private var signedIn: Bool { accounts.contains(where: \.isSignedIn) }

    /// The steps a first-time person needs in Google Cloud, each opening the right page.
    private static let steps: [(title: String, detail: String, button: String, url: String)] = [
        ("Create a project", "Any name works, for example Muster.", "Open", "https://console.cloud.google.com/projectcreate"),
        ("Turn on the APIs", "Gmail, Calendar, Drive, Docs and Sheets, in one click: select the project and press Enable.", "Enable",
         "https://console.cloud.google.com/flows/enableapi?apiid=gmail.googleapis.com,calendar-json.googleapis.com,drive.googleapis.com,docs.googleapis.com,sheets.googleapis.com"),
        ("Set up the sign-in screen", "Get started, choose External, and under Audience add your Google address, and the address of anyone else whose account you will add, as test users.", "Open",
         "https://console.cloud.google.com/auth/overview"),
        ("Create a Desktop client", "Create client, Application type Desktop app. Copy its Client ID and Client secret into the fields below.", "Open",
         "https://console.cloud.google.com/auth/clients/create"),
    ]

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .top) {
                Text("Your teammates read Gmail, Calendar, Drive, Docs and Sheets through a Google Cloud client of your own; Muster ships none. Reading is free; a draft, an event or a sheet row asks you in the chat.")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if signedIn {
                    Spacer(minLength: 12)
                    Button(showsGuide ? "Hide setup" : "Setup steps") { showsGuide.toggle() }
                        .buttonStyle(TextLinkStyle(color: Theme.secondary))
                }
            }

            if !signedIn || showsGuide {
                SettingsLabeledGroup("Set it up once", detail: "About five minutes in Google Cloud. Each button opens the right page.") {
                    ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                        if index > 0 { SettingsHairline() }
                        StepRow(number: index + 1, title: step.title, detail: step.detail, button: step.button) {
                            if let url = URL(string: step.url) { NSWorkspace.shared.open(url) }
                        }
                    }
                }
                SettingsLabeledGroup("Your client") {
                    SettingsFieldRow(title: "Client ID") {
                        TextField("Ends in .apps.googleusercontent.com", text: $clientID)
                            .onSubmit(saveClient)
                    }
                    SettingsHairline()
                    SettingsFieldRow(title: "Client secret") {
                        SecureField("Starts with GOCSPX-", text: $secret)
                            .onSubmit(saveSecret)
                    }
                }
            }

            ForEach(Array(accounts.enumerated()), id: \.element.id) { index, account in
                GoogleAccountSection(account: account, isFirst: index == 0, isOnly: accounts.count == 1,
                                     clientReady: clientReady, saveClient: saveBoth)
            }

            if signedIn {
                HStack(alignment: .top, spacing: 12) {
                    Text("Someone else's account, a parent's say, can be added with their yes; give it a name and pick it in the teammate that looks after it. A client left in Testing signs everyone out after 7 days: Publish app on Google's Audience page keeps them in, with Google's \"unverified app\" notice at sign-in.")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Add Another Account") { model.addGoogleAccount() }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
        }
        .padding(20)
        }
        .scrollIndicators(.automatic)
        .animation(Theme.settle, value: signedIn)
        .animation(Theme.settle, value: showsGuide)
        .animation(Theme.settle, value: accounts.count)
        .onAppear {
            clientID = model.googleLink?.clientID ?? ""
            secret = model.googleClientSecret()
            // There is always a first account to choose apps for and sign in to.
            if accounts.isEmpty { model.addGoogleAccount() }
        }
    }

    private var clientReady: Bool {
        clientID.contains(".apps.googleusercontent.com") || model.googleLink?.clientID.contains(".apps.googleusercontent.com") == true
    }

    private func saveClient() { model.setGoogleClientID(clientID) }

    private func saveSecret() {
        try? model.setGoogleClientSecret(secret)
    }

    /// The fields typed but not yet submitted are kept before Google is asked.
    private func saveBoth() {
        if !clientID.isEmpty { saveClient() }
        if !secret.isEmpty { saveSecret() }
    }
}

/// One Google account: who it is, a name for the crew, signing in and out, and its own apps.
private struct GoogleAccountSection: View {
    @Environment(AppModel.self) private var model
    let account: GoogleAccount
    let isFirst: Bool
    let isOnly: Bool
    let clientReady: Bool
    let saveClient: () -> Void
    @State private var label = ""
    @State private var problem: String?
    @State private var signingIn = false

    private var signedIn: Bool { account.isSignedIn }

    var body: some View {
        SettingsLabeledGroup(title) {
            HStack(spacing: 12) {
                Circle().fill(signedIn ? Theme.tint(.sage) : Theme.hairlineStrong).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.email ?? "Not signed in")
                        .font(Theme.settingTitle)
                        .foregroundStyle(Theme.text)
                    Text(problem ?? (signedIn ? "Connected with your own client" : "Choose its apps below first; signing in asks Google for exactly those."))
                        .font(Theme.rowDetail)
                        .foregroundStyle(problem == nil ? Theme.secondary : Theme.danger)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if signedIn {
                    Button("Sign Out") {
                        model.signOutOfGoogle(account.id)
                        problem = nil
                    }
                    .buttonStyle(SecondaryButtonStyle())
                } else {
                    Button(action: signIn) {
                        ZStack {
                            if signingIn { ProgressView().controlSize(.small) }
                            Text("Sign in with Google").opacity(signingIn ? 0 : 1)
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(signingIn || !clientReady)
                }
                if !isOnly {
                    Button("Remove…") { Removal.googleAccount(account, from: model).ask() }
                        .buttonStyle(SecondaryButtonStyle())
                        .help("Sign this account out and forget it. Teammates that read it go back to the first.")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            if !isOnly {
                SettingsHairline()
                SettingsFieldRow(title: "Name") {
                    TextField(isFirst ? "Mine" : "Dad, Lucía, Work…", text: $label)
                        .onSubmit { model.renameGoogleAccount(account.id, to: label) }
                }
            }
            ForEach(GoogleApp.allCases) { app in
                SettingsHairline()
                appRow(app)
            }
        }
        .animation(Theme.settle, value: signedIn)
        .onAppear { label = account.label }
        .task(id: label) {
            guard !isOnly, label != account.label else { return }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            model.renameGoogleAccount(account.id, to: label)
        }
        .onDisappear {
            if !isOnly, label != account.label {
                model.renameGoogleAccount(account.id, to: label)
            }
        }
    }

    private var title: String {
        if isOnly { return "Your account" }
        if !account.label.isEmpty { return account.label }
        return isFirst ? "Your account" : "Another account"
    }

    /// An app, its switch, and what it needs: ready, waiting for Google, or access to grant.
    private func appRow(_ app: GoogleApp) -> some View {
        let chosen = account.apps.contains(app)
        let ready = account.isOn(app)
        return HStack(spacing: 12) {
            ConnectorIcon(brand: app.brand, symbol: app.symbol, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(Theme.settingTitle).foregroundStyle(Theme.text)
                Text(app.summary).font(Theme.rowDetail).foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 8)
            Group {
                if ready {
                    Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.tint(.sage))
                } else if chosen, signedIn, signingIn {
                    HStack(spacing: 5) { ProgressView().controlSize(.mini); Text("Asking Google…") }
                        .foregroundStyle(Theme.secondary)
                } else if chosen, signedIn {
                    Button("Grant Access", action: signIn).buttonStyle(.pill)
                } else if chosen {
                    Text("After sign-in").foregroundStyle(Theme.tertiary)
                }
            }
            .font(Theme.statusLabel)
            Toggle(app.name, isOn: Binding(get: { chosen }, set: { on in set(app, on: on) }))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .animation(Theme.settle, value: ready)
    }

    private func signIn() {
        saveClient()
        problem = nil
        signingIn = true
        let id = account.id
        Task {
            problem = await model.signInToGoogle(id, open: { NSWorkspace.shared.open($0) })
            signingIn = false
        }
    }

    /// Choosing an app is enough before sign-in; once signed in, an app Google has not granted yet
    /// is asked for right away instead of bouncing back off.
    private func set(_ app: GoogleApp, on: Bool) {
        let ready = model.setGoogle(app, on: on, in: account.id)
        if on, !ready, signedIn { signIn() }
    }
}

/// One numbered step of a setup, with the button that opens where it happens.
private struct StepRow: View {
    let number: Int
    let title: String
    let detail: String
    let button: String
    let action: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(Theme.stepNumber)
                .foregroundStyle(Theme.text)
                .frame(width: 24, height: 24)
                .background(Theme.canvas, in: Circle())
                .overlay(Circle().strokeBorder(Theme.hairlineStrong, lineWidth: 1))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.settingTitle).foregroundStyle(Theme.text)
                Text(detail)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button(action: action) {
                Label(button, systemImage: "arrow.up.forward").labelStyle(StepButtonLabel())
            }
            .buttonStyle(.pill)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

private struct StepButtonLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.title
            configuration.icon.font(Theme.Glyph.linkArrow)
        }
    }
}
