import AppKit
import MusterCore
import SwiftUI

/// An email or message a teammate wrote for the person: every field editable in place, then
/// sent from one of the person's mailboxes, opened in their mail app, copied, or discarded. The
/// teammate never sends it; the person's click on Send does.
struct DraftCard: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let draft: Draft
    let agentID: UUID

    @State private var to = ""
    @State private var cc = ""
    @State private var subject = ""
    @State private var text = ""
    @State private var expanded = false
    @State private var loaded = false
    @State private var fromID: UUID?
    @State private var sending = false
    @State private var failure: String?

    private var sent: Bool { draft.status == .sent }
    private var from: MailAccount? {
        model.mailAccounts.first { $0.id == fromID } ?? model.mailAccounts.first
    }

    private var isEmail: Bool { draft.kind == .email }

    var body: some View {
        if draft.status == .discarded {
            discarded
        } else {
            card
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: isEmail ? "envelope" : "text.bubble")
                    .font(Theme.Glyph.draftHeader)
                    .foregroundStyle(Theme.secondary)
                Text(title)
                    .font(Theme.cardTitle)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Spacer(minLength: 8)
                StatusPill(status: draft.status)
            }
            .padding(.horizontal, 14)
            .frame(height: 40)

            // The fields sit in an inner panel: 10 pt corners, 8 pt inside the card's 18.
            VStack(alignment: .leading, spacing: 0) {
                if isEmail, sent || !model.mailAccounts.isEmpty {
                    FromRow(accounts: model.mailAccounts, selection: $fromID, sentFrom: draft.sentFrom)
                    divider
                }
                if isEmail {
                    FieldRow(label: "To", text: $to, prompt: "name@example.com", editable: !sent)
                    divider
                    // Once it has gone, an empty Cc is no field to fill: it is left out.
                    if !sent || !cc.isEmpty {
                        FieldRow(label: "Cc", text: $cc, prompt: "Optional", editable: !sent)
                        divider
                    }
                    FieldRow(label: "Subject", text: $subject, prompt: "Subject", emphasis: true, editable: !sent)
                    divider
                }
                bodyField
            }
            .background(Theme.codeBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.codeBorder, lineWidth: 1)
            }
            .padding(.horizontal, 8)

            HStack(spacing: 8) {
                if isEmail, sent {
                    // The pill says it went, and From says from where: the foot only offers what is left.
                    Button("Copy", action: copy)
                        .buttonStyle(SecondaryButtonStyle())
                } else if isEmail, from != nil {
                    // Sending is the person's own click: that is the approval.
                    Button(action: send) {
                        ZStack {
                            if sending { ProgressView().controlSize(.small) }
                            Label("Send", systemImage: "paperplane.fill").opacity(sending ? 0 : 1)
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(sending || Draft.addresses(to).isEmpty)
                    .help("Send now from \(from?.address ?? "your mailbox")")
                    Button("Open in Mail", action: openInMail)
                        .buttonStyle(SecondaryButtonStyle())
                    Button("Copy", action: copy)
                        .buttonStyle(SecondaryButtonStyle())
                } else if isEmail {
                    Button("Open in Mail", action: openInMail)
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(Draft.addresses(to).isEmpty && subject.isEmpty)
                        .help("Opens the draft in your mail app, ready to send")
                    Button("Copy", action: copy)
                        .buttonStyle(SecondaryButtonStyle())
                } else {
                    Button("Copy", action: copy)
                        .buttonStyle(PrimaryButtonStyle())
                }
                if !sent {
                    Button("Discard") { commit(.discarded) }
                        .buttonStyle(SecondaryButtonStyle())
                }
                Spacer()
                if isEmail, !sent, model.mailAccounts.isEmpty {
                    Button("Send from your address…") {
                        NotificationCenter.default.post(name: .musterShowSettings, object: nil, userInfo: ["tab": SettingsView.Tab.mail.rawValue])
                    }
                    .buttonStyle(TextLinkStyle(color: Theme.secondary))
                }
            }
            .padding(12)
            if let failure {
                Text(failure)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.danger)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .frame(maxWidth: Theme.cardWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear(perform: load)
        .onDisappear { commit(nil) }
        .animation(Theme.settle, value: expanded)
        .animation(Theme.settle, value: draft.status)
    }

    private func send() {
        guard let account = from else { return }
        commit(nil)
        sending = true
        failure = nil
        Task {
            failure = await model.sendDraft(message.id, of: agentID, from: account.id)
            sending = false
        }
    }

    private var title: String {
        if isEmail { return sent ? "Email" : "Email draft" }
        return "Message draft\(draft.channel.map { " · \($0)" } ?? "")"
    }

    /// Inset the same on both sides, inside the panel.
    private var divider: some View {
        Rectangle().fill(Theme.codeBorder).frame(height: 1).padding(.horizontal, 12)
    }

    /// The words: as tall as they are, between three lines and twelve, with Show more past that.
    /// Sent, they are text to read and select, not a field.
    private var bodyField: some View {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            // About 78 characters a line at the card's width, in the body's 14 pt.
            .reduce(0) { $0 + max(1, Int(ceil(Double($1.count) / 78))) }
        let long = lines > 12
        let shown = expanded ? min(lines, 30) : min(max(lines, sent ? 1 : 3), 12)
        return Group {
            if sent {
                Text(text)
                    .font(Theme.body)
                    .foregroundStyle(Theme.text)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .lineLimit(expanded ? nil : 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            } else {
                TextEditor(text: $text)
                    .font(Theme.body)
                    .scrollContentBackground(.hidden)
                    .scrollDisabled(!expanded)
                    .frame(height: CGFloat(shown) * 18 + 6)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 8)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if long {
                Button(expanded ? "Show less" : "Show more") { expanded.toggle() }
                    .buttonStyle(.quiet)
                    .font(Theme.smallButton)
                    .foregroundStyle(Theme.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Theme.codeBackground, in: Capsule())
                    .padding(8)
            }
        }
    }

    private var discarded: some View {
        HStack(spacing: 7) {
            Image(systemName: "envelope.badge.minus")
                .font(Theme.Glyph.cardLine)
            Text(isEmail ? "Discarded the email\(draft.to.first.map { " to \($0)" } ?? "")" : "Discarded the message")
                .font(Theme.rowDetail)
            Button("Restore") { commit(.ready) }
                .buttonStyle(.textLink)
        }
        .foregroundStyle(Theme.tertiary)
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        to = draft.to.joined(separator: ", ")
        cc = draft.cc.joined(separator: ", ")
        subject = draft.subject
        text = draft.body
    }

    /// Writes the edited fields back, and the new status if there is one.
    private func commit(_ status: Draft.Status?) {
        guard loaded else { return }
        let edited = (Draft.addresses(to), Draft.addresses(cc), subject, text)
        let changed = edited != (draft.to, draft.cc, draft.subject, draft.body)
        guard changed || status != nil else { return }
        model.updateDraft(message.id, of: agentID) { draft in
            (draft.to, draft.cc, draft.subject, draft.body) = edited
            if let status { draft.status = status }
        }
    }

    private func openInMail() {
        commit(.opened)
        var current = draft
        (current.to, current.cc, current.subject, current.body) = (Draft.addresses(to), Draft.addresses(cc), subject, text)
        if let url = current.mailtoURL { NSWorkspace.shared.open(url) }
    }

    private func copy() {
        Pasteboard.copy(isEmail && !subject.isEmpty ? "\(subject)\n\n\(text)" : text)
        commit(draft.status == .opened ? nil : .copied)
    }
}

private struct FieldRow: View {
    let label: String
    @Binding var text: String
    let prompt: String
    var emphasis = false
    /// Sent, a field is text to read in the text's own color, not a field greyed out.
    var editable = true

    var body: some View {
        HStack(spacing: 10) {
            Text(label)
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.tertiary)
                .frame(width: 54, alignment: .leading)
            if editable {
                TextField(label, text: $text, prompt: Text(prompt))
                    .textFieldStyle(.plain)
                    .font(font)
                    .foregroundStyle(Theme.text)
            } else {
                Text(text)
                    .font(font)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
    }

    private var font: Font { emphasis ? Theme.fieldEmphasis : Theme.field }
}

/// Which of the person's mailboxes it goes out from: a menu when there are several.
private struct FromRow: View {
    let accounts: [MailAccount]
    @Binding var selection: UUID?
    let sentFrom: String?

    var body: some View {
        HStack(spacing: 10) {
            Text("From")
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.tertiary)
                .frame(width: 54, alignment: .leading)
            if let sentFrom {
                Text(sentFrom).font(Theme.field).foregroundStyle(Theme.text)
            } else if accounts.count > 1 {
                Picker("From", selection: Binding(get: { selection ?? accounts.first?.id }, set: { selection = $0 })) {
                    ForEach(accounts) { Text($0.address).tag(Optional($0.id)) }
                }
                .labelsHidden()
                .fixedSize()
            } else if let only = accounts.first {
                Text(only.address).font(Theme.field).foregroundStyle(Theme.text)
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
    }
}

/// Where a draft stands, in one quiet pill. Fixed width, so the header never shifts.
private struct StatusPill: View {
    let status: Draft.Status

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(status == .ready ? Theme.tint(.amber) : Theme.tint(.sage))
                .frame(width: 6, height: 6)
            Text(label)
        }
        .font(Theme.statusLabel)
        .foregroundStyle(Theme.secondary)
        .padding(.horizontal, 9)
        .frame(height: 22)
        .background(Theme.codeBackground, in: Capsule())
    }

    private var label: String {
        switch status {
        case .ready: "Ready to send"
        case .opened: "Opened in Mail"
        case .copied: "Copied"
        case .discarded: "Discarded"
        case .sent: "Sent"
        }
    }
}
