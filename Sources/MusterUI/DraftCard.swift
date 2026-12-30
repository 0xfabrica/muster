import AppKit
import MusterCore
import SwiftUI

/// An email or message a teammate wrote for the person: every field editable in place, then
/// sent from one of the person's mailboxes, opened in their mail app, copied, or discarded. The
/// teammate never sends it; the person's click on Send does.
struct DraftCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let message: ChatMessage
    let draft: Draft
    let agentID: UUID
    var inCarousel = false

    @State private var to = ""
    @State private var cc = ""
    @State private var subject = ""
    @State private var text = ""
    @FocusState private var editingReply: Bool
    @State private var expanded = false
    @State private var loaded = false
    @State private var fromID: UUID?
    @State private var sending = false
    @State private var failure: String?

    private var hasThread: Bool { draft.replyToPost?.link != nil }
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
                .disabled(draft.isXDraft && (sending || model.publishingXDraftIDs.contains(message.id)))
                .onChange(of: draft.status) { _, status in
                    if draft.isXDraft, status == .sent { text = draft.body }
                }
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let post = draft.replyToPost, let url = post.link {
                XReplyThread(post: post, url: url, status: draft.status,
                             account: sent ? draft.sentFrom : model.verifiedXHandle.map { "@" + $0 },
                             photo: sent ? draft.sentPhoto : model.xAccount?.photo, copy: copy,
                             edit: { editingReply = true })
                bodyField
                    .frame(minHeight: Theme.Conversation.replyMinHeight, alignment: .top)
                    .padding(.leading, Theme.Conversation.postAvatar + Theme.Conversation.postGap)
                    .padding(.trailing, Theme.Conversation.inset)
            } else {
                HStack(spacing: 8) {
                    Image(systemName: isEmail ? "envelope" : "text.bubble")
                        .font(Theme.Glyph.draftHeader)
                        .foregroundStyle(Theme.secondary)
                    Text(title)
                        .font(Theme.cardTitle)
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    if draft.isXDraft, !sent, let handle = model.verifiedXHandle {
                        Text("· @\(handle)")
                            .font(Theme.smallDetail)
                            .foregroundStyle(Theme.tertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    StatusPill(status: draft.status, isX: draft.isXDraft)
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
            }

            if inCarousel { Spacer(minLength: 0) }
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
                } else if draft.isXDraft, sent {
                    if let url = draft.publishedURL.flatMap(URL.init(string:)) ?? draft.replyToPost?.link {
                        Button {
                            openOnX(url)
                        } label: {
                            Label("Open on X", systemImage: "arrow.up.right")
                        }
                        .buttonStyle(PrimaryButtonStyle())
                        .help("Open published post on X")
                    }
                    if !hasThread {
                        Button("Copy", action: copy)
                            .buttonStyle(SecondaryButtonStyle())
                    }
                } else if draft.isXDraft, model.hasXPostAccess {
                    // Publishing is the person's own click: that is the approval.
                    Button(action: publishOnX) {
                        ZStack {
                            if sending { ProgressView().controlSize(.small) }
                            Label("Post on X", systemImage: "paperplane.fill").opacity(sending ? 0 : 1)
                        }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .fixedSize()
                    .disabled(sending || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help(model.xAccount.flatMap { $0.handle.isEmpty ? nil : "Publish now from @\($0.handle)" } ?? "Publish now on X")
                    if !hasThread {
                        Button("Copy", action: copy)
                            .buttonStyle(SecondaryButtonStyle())
                            .fixedSize()
                    }
                    if !inCarousel, let url = draft.replyToPost?.link {
                        Button {
                            openOnX(url)
                        } label: {
                            Label("Open on X", systemImage: "arrow.up.right")
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        .fixedSize()
                        .help("Open original post on X")
                    }
                } else {
                    if !hasThread {
                        Button("Copy", action: copy)
                            .buttonStyle(PrimaryButtonStyle())
                    }
                    if let url = draft.replyToPost?.link {
                        Button {
                            openOnX(url)
                        } label: {
                            Label("Open on X", systemImage: "arrow.up.right")
                        }
                        .buttonStyle(SecondaryButtonStyle())
                        .help("Open original post on X")
                    }
                }
                if !sent {
                    Button("Discard") { commit(.discarded) }
                        .buttonStyle(SecondaryButtonStyle())
                }
                Spacer(minLength: 4)
                if draft.isXDraft, !sent {
                    if !model.hasXPostAccess, !inCarousel {
                        Button("Connect X…") {
                            NotificationCenter.default.post(name: .musterShowSettings, object: nil, userInfo: ["tab": SettingsView.Tab.x.rawValue])
                        }
                        .buttonStyle(TextLinkStyle(color: Theme.secondary))
                    }
                    Text("\(text.count) / 280")
                        .font(Theme.meta.monospacedDigit())
                        .foregroundStyle(text.count > 280 ? Theme.danger : Theme.tertiary)
                } else if draft.isXDraft, draft.replyToPost == nil, sent, let fromHandle = draft.sentFrom, !fromHandle.isEmpty {
                    Text(fromHandle)
                        .font(Theme.smallDetail)
                        .foregroundStyle(Theme.tertiary)
                }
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
        .animation(reduceMotion ? nil : Theme.settle, value: expanded)
        .animation(reduceMotion ? nil : Theme.settle, value: draft.status)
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

    private func publishOnX() {
        commit(nil)
        sending = true
        failure = nil
        Task {
            failure = await model.publishXDraft(message.id, of: agentID)
            sending = false
        }
    }

    private var title: String {
        if isEmail { return sent ? "Email" : "Email draft" }
        if draft.isXDraft {
            if sent { return draft.replyToPost == nil ? "Posted on X" : "Reply posted · X" }
            return draft.replyToPost == nil ? "Post draft · X" : "Reply draft · X"
        }
        return "Message draft\(draft.channel.map { " · \($0)" } ?? "")"
    }

    /// Inset the same on both sides, inside the panel.
    private var divider: some View {
        Rectangle().fill(Theme.codeBorder).frame(height: 1).padding(.horizontal, 12)
    }

    /// The words: as tall as they are, between three lines and twelve, with Show more past that.
    /// Sent, they are text to read and select, not a field.
    private var bodyField: some View {
        let charsPerLine: Double = (draft.isXDraft || inCarousel) ? 46 : 78
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            .reduce(0) { $0 + max(1, Int(ceil(Double($1.count) / charsPerLine))) }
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
                    .focused($editingReply)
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
            Image(systemName: isEmail ? "envelope.badge.minus" : "text.bubble")
                .font(Theme.Glyph.cardLine)
            Text(isEmail ? "Discarded the email\(draft.to.first.map { " to \($0)" } ?? "")" : "Discarded the draft")
                .font(Theme.rowDetail)
            if inCarousel { Spacer(minLength: 8) }
            Button("Restore") { commit(.ready) }
                .buttonStyle(.textLink)
        }
        .foregroundStyle(Theme.tertiary)
        .padding(.horizontal, inCarousel ? 14 : 0)
        .padding(.vertical, inCarousel ? 12 : 0)
        .background {
            if inCarousel {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Theme.raised)
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Theme.hairline, lineWidth: Theme.Conversation.edge)
                    }
            }
        }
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
    /// Terminal `.sent` drafts are immutable so copying or closing never reverts them.
    private func commit(_ status: Draft.Status?) {
        guard loaded, !sent else { return }
        let edited = (Draft.addresses(to), Draft.addresses(cc), subject, text)
        let changed = edited != (draft.to, draft.cc, draft.subject, draft.body)
        guard changed || status != nil else { return }
        model.updateDraft(message.id, of: agentID) { draft in
            guard draft.status != .sent else { return }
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
        commit(draft.status == .ready ? .copied : nil)
    }

    private func openOnX(_ url: URL) {
        commit(nil)
        NSWorkspace.shared.open(url)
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
    var isX = false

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
        case .ready: isX ? "Ready to post" : "Ready to send"
        case .opened: "Opened in Mail"
        case .copied: "Copied"
        case .discarded: "Discarded"
        case .sent: isX ? "Posted" : "Sent"
        }
    }
}

/// Keep adjacent post drafts together. Each card retains its own edits and review status.
struct PostDraftsRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let messages: [ChatMessage]
    let agentID: UUID
    @State private var visibleID: UUID?

    private var index: Int { messages.firstIndex { $0.id == visibleID } ?? 0 }

    var body: some View {
        VStack(spacing: Theme.actionGap) {
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: Theme.Conversation.postGap) {
                    ForEach(messages) { message in
                        if let draft = message.draft {
                            DraftCard(message: message, draft: draft, agentID: agentID, inCarousel: true)
                                .containerRelativeFrame(.horizontal) { width, _ in
                                    min(Theme.Conversation.postWidth, max(0, width - Theme.Conversation.postPeek))
                                }
                                .id(message.id)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $visibleID, anchor: .leading)
            HStack(spacing: Theme.actionGap) {
                ChromeButton(symbol: "chevron.left", help: "Previous post") { move(-1) }
                    .disabled(index == 0)
                Text("\(index + 1) / \(messages.count)")
                    .font(Theme.meta)
                    .foregroundStyle(Theme.secondary)
                    .accessibilityLabel("Post \(index + 1) of \(messages.count)")
                ChromeButton(symbol: "chevron.right", help: "Next post") { move(1) }
                    .disabled(index == messages.count - 1)
            }
        }
    }

    private func move(_ step: Int) {
        let next = index + step
        guard messages.indices.contains(next) else { return }
        withAnimation(reduceMotion ? nil : Theme.settle) { visibleID = messages[next].id }
    }
}

private struct XReplyThread: View {
    typealias Style = Theme.Conversation
    let post: Draft.XPost
    let url: URL
    let status: Draft.Status
    let account: String?
    let photo: Data?
    let copy: () -> Void
    let edit: () -> Void
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: Style.panelActionGap) {
            HStack(alignment: .top, spacing: Style.postGap) {
                VStack(spacing: Style.panelActionGap) {
                    avatar(post.photo, fallback: post.handle)
                    Capsule().fill(Theme.codeBorder).frame(width: Style.rim)
                }
                VStack(alignment: .leading, spacing: Style.panelActionGap) {
                    HStack(spacing: Theme.actionGap) {
                        Button { NSWorkspace.shared.open(url) } label: {
                            Text(verbatim: post.displayName ?? "@" + post.handle)
                                .font(Style.name)
                        }
                        .buttonStyle(TextLinkStyle(color: Theme.text))
                        .help("Open original post on X")
                        if post.verified == true {
                            Image(systemName: "checkmark.seal.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Style.postVerified)
                                .accessibilityLabel("Verified on X")
                                .help("Verified on X")
                        }
                        if post.displayName != nil {
                            Text(verbatim: "@" + post.handle).layoutPriority(1)
                        }
                        if let date = post.postedAt {
                            TimelineView(.everyMinute) { _ in
                                Text(verbatim: "· " + (post.age(at: .now) ?? ""))
                            }
                            .fixedSize()
                            .help(date.formatted())
                        }
                    }
                    .lineLimit(1)
                    .font(Style.detail)
                    .foregroundStyle(Theme.secondary)
                    if let excerpt = post.excerpt, !excerpt.isEmpty {
                        Text(verbatim: excerpt)
                            .font(Theme.body)
                            .foregroundStyle(Theme.text)
                            .lineLimit(Style.excerptLines)
                            .textSelection(.enabled)
                    }
                }
                .padding(.bottom, Style.postGap)
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Style.postGap) {
                avatar(photo, fallback: account ?? "You")
                Text(status == .sent ? "Replied to @\(post.handle)" : account ?? "Your reply")
                    .font(Style.name)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .help(account ?? "Your reply")
                Spacer(minLength: 0)
                if status != .sent {
                    ChromeButton(symbol: "pencil", help: "Edit reply", action: edit)
                }
                ChromeButton(symbol: copied ? "checkmark" : "doc.on.doc", help: copied ? "Copied" : "Copy reply") {
                    copy()
                    copied = true
                }
                .settles($copied, to: false, after: 1.5)
            }
        }
        .padding([.top, .horizontal], Style.inset)
    }

    private func avatar(_ bytes: Data?, fallback: String) -> some View {
        ZStack {
            Circle().fill(Theme.codeBorder)
            if let bytes, let image = NSImage(data: bytes) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Text(fallback.drop(while: { $0 == "@" }).prefix(1).uppercased())
                    .font(Style.name).foregroundStyle(Theme.secondary)
            }
        }
        .frame(width: Style.postAvatar, height: Style.postAvatar)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}
