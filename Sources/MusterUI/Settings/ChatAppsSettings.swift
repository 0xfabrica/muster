import AppKit
import MusterCore
import SwiftUI

/// Telegram and Slack: the person's own bot or app, one paired chat, one teammate answering there.
struct ChatAppsSettings: View {
    @Environment(AppModel.self) private var model
    @State private var token = ""
    @State private var agentID: UUID?
    @State private var connecting = false
    @State private var problem: String?
    @FocusState private var tokenFocused: Bool

    private var selectedAgentID: UUID? {
        agentID ?? model.telegram?.agentID ?? model.slack?.agentID ?? model.agents.first?.id
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("Talk to a teammate from Telegram or Slack while Muster is open. Only the chat you pair is answered, and anything that needs your OK waits here on the Mac.")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                SettingsLabeledGroup("Teammate") {
                    SettingsMenuRow(
                        title: "Who answers",
                        detail: "Replies to messages from your paired Telegram or Slack chat."
                    ) {
                        Picker("Who answers", selection: Binding(
                            get: { selectedAgentID },
                            set: { picked in
                                agentID = picked
                                guard let picked else { return }
                                if model.telegram != nil { model.setTelegramTeammate(picked) }
                                if model.slack != nil { model.setSlackTeammate(picked) }
                            }
                        )) {
                            ForEach(model.agents) { Text($0.name).tag(Optional($0.id)) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }

                SettingsLabeledGroup("Connections") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            Image(systemName: "paperplane")
                                .font(Theme.Glyph.service)
                                .foregroundStyle(Theme.secondary)
                                .frame(width: 28, height: 28)
                                .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Telegram").font(Theme.settingTitle).foregroundStyle(Theme.text)
                                telegramStatus
                            }
                            Spacer(minLength: 8)
                            if let link = model.telegram, link.chatID == nil, let code = model.telegramPairingCode {
                                CopyCommandPill(command: "/start \(code)", help: "Copy pairing command")
                            }
                            if model.telegram != nil {
                                Button("Disconnect…") { Removal.telegram(from: model).ask() }
                                    .buttonStyle(SecondaryButtonStyle())
                            }
                        }

                        if model.telegram == nil {
                            Text("Create a bot with @BotFather in Telegram, then paste its token here.")
                                .font(Theme.rowDetail)
                                .foregroundStyle(Theme.tertiary)
                            HStack(spacing: 8) {
                                SecureField("123456789:AA…", text: $token)
                                    .textFieldStyle(.plain)
                                    .font(Theme.body)
                                    .focused($tokenFocused)
                                    .padding(.horizontal, 10)
                                    .frame(height: 32)
                                    .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(tokenFocused ? Theme.focusRing : Theme.hairlineStrong, lineWidth: 1)
                                    )
                                    .onSubmit(connect)
                                Button(connecting ? "Checking…" : "Connect", action: connect)
                                    .buttonStyle(PrimaryButtonStyle())
                                    .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || connecting || selectedAgentID == nil)
                            }
                        }
                        if let problem {
                            Text(problem)
                                .font(Theme.rowDetail)
                                .foregroundStyle(Theme.danger)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)

                    SettingsHairline()

                    SlackSection(agentID: selectedAgentID)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// One line, always: not connected, waiting for the pairing code, or paired.
    private var telegramStatus: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(model.telegram?.chatID != nil ? Theme.tint(.sage) : model.telegram != nil ? Theme.tint(.amber) : Theme.hairlineStrong)
                .frame(width: 6, height: 6)
            Group {
                if let link = model.telegram {
                    if link.chatID != nil {
                        Text("Paired with @\(link.botName)")
                    } else if let code = model.telegramPairingCode {
                        Text("Send /\u{2060}start\u{00A0}\(code) to @\(link.botName)").textSelection(.enabled)
                    } else {
                        Text("@\(link.botName) is waiting to be paired")
                    }
                } else {
                    Text("Not connected")
                }
            }
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(Theme.rowDetail)
        .foregroundStyle(Theme.secondary)
        .frame(minHeight: 18, alignment: .leading)
    }

    private func connect() {
        guard let teammate = selectedAgentID else { return }
        connecting = true
        problem = nil
        Task {
            do {
                try await model.connectTelegram(token: token, agentID: teammate)
                token = ""
            } catch {
                problem = error.localizedDescription
            }
            connecting = false
        }
    }
}

/// Slack: an app the person creates with Socket Mode on, answering them in direct messages.
private struct SlackSection: View {
    @Environment(AppModel.self) private var model
    let agentID: UUID?
    @State private var appToken = ""
    @State private var botToken = ""
    @State private var connecting = false
    @State private var problem: String?
    @FocusState private var focusedField: Field?

    private enum Field { case app, bot }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "number")
                    .font(Theme.Glyph.service)
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 28, height: 28)
                    .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Slack").font(Theme.settingTitle).foregroundStyle(Theme.text)
                    HStack(spacing: 6) {
                        Circle()
                            .fill(model.slack?.userID != nil ? Theme.tint(.sage) : model.slack != nil ? Theme.tint(.amber) : Theme.hairlineStrong)
                            .frame(width: 6, height: 6)
                        Group {
                            if let link = model.slack {
                                if link.userID != nil {
                                    Text("Paired in \(link.team)")
                                } else if let code = model.slackPairingCode {
                                    Text("Message the app: pair \(code)").textSelection(.enabled)
                                } else {
                                    Text("Waiting to be paired in \(link.team)")
                                }
                            } else {
                                Text(problem ?? "Not connected")
                                    .foregroundStyle(problem == nil ? Theme.secondary : Theme.danger)
                            }
                        }
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .frame(minHeight: 18, alignment: .leading)
                }
                Spacer(minLength: 8)
                if let link = model.slack, link.userID == nil, let code = model.slackPairingCode {
                    CopyCommandPill(command: "pair \(code)", help: "Copy pairing command")
                }
                if model.slack != nil {
                    Button("Disconnect…") { Removal.slack(from: model).ask() }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
            if model.slack == nil {
                Text("Create a Slack app with Socket Mode and the im:history and chat:write scopes, then paste both tokens.")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    tokenField("xapp-…", text: $appToken, field: .app)
                    tokenField("xoxb-…", text: $botToken, field: .bot)
                    Button(connecting ? "Checking…" : "Connect", action: connect)
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(
                            appToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || botToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || connecting || agentID == nil
                        )
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private func tokenField(_ prompt: String, text: Binding<String>, field: Field) -> some View {
        SecureField(prompt, text: text)
            .textFieldStyle(.plain)
            .font(Theme.body)
            .focused($focusedField, equals: field)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(focusedField == field ? Theme.focusRing : Theme.hairlineStrong, lineWidth: 1)
            )
            .onSubmit(connect)
    }

    private func connect() {
        guard let teammate = agentID else { return }
        connecting = true
        problem = nil
        Task {
            do {
                try await model.connectSlack(appToken: appToken, botToken: botToken, agentID: teammate)
                appToken = ""
                botToken = ""
            } catch {
                problem = error.localizedDescription
            }
            connecting = false
        }
    }
}

private struct CopyCommandPill: View {
    let command: String
    let help: String
    @State private var copied = false

    var body: some View {
        Button {
            Pasteboard.copy(command)
            copied = true
        } label: {
            Label(copied ? "Copied" : "Copy Code", systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(.pill)
        .settles($copied, to: false, after: 1.6)
        .help(help)
    }
}
