import Foundation

/// Mail: the person's own mailboxes and sending a draft through them.
extension AppModel {
    // MARK: Mail

    public var mailAccounts: [MailAccount] { rest.mailAccounts }

    /// Saves the mailbox, with its password in the Keychain. An account with the same address
    /// is replaced, so editing one never leaves two.
    @discardableResult
    public func saveMailAccount(_ account: MailAccount, password: String?) throws -> MailAccount {
        var account = account
        account.address = account.address.trimmingCharacters(in: .whitespacesAndNewlines)
        account.host = account.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard account.address.contains("@"), !account.host.isEmpty, account.port > 0 else {
            throw MailError.failed("An account needs an address, a server and a port.")
        }
        if let existing = rest.mailAccounts.first(where: { $0.address.caseInsensitiveCompare(account.address) == .orderedSame }) {
            account.id = existing.id
        }
        if let password, !password.isEmpty { try rememberSecret(password, for: account.secretKey) }
        if let index = rest.mailAccounts.firstIndex(where: { $0.id == account.id }) {
            state.mailAccounts[index] = account
        } else {
            state.mailAccounts.append(account)
        }
        save()
        return account
    }

    /// A short email from the account to itself, so the person knows the settings work before a
    /// teammate's draft depends on them.
    public func sendTestMail(_ accountID: UUID) async -> String? {
        guard let account = rest.mailAccounts.first(where: { $0.id == accountID }) else { return MailError.noAccount.localizedDescription }
        let domain = account.address.split(separator: "@").last.map(String.init) ?? "muster.local"
        let text = MailMessage.render(
            from: account, to: [account.address], cc: [], subject: "Muster can send from \(account.address)",
            body: "This is a test from Muster. Drafts your teammates write can now go out from this address when you press Send.",
            date: clock(), id: "\(UUID().uuidString)@\(domain)"
        )
        do {
            try await sendMail(account, cachedSecret(account.secretKey) ?? "", [account.address], text)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    public func deleteMailAccount(_ id: UUID) {
        guard let account = rest.mailAccounts.first(where: { $0.id == id }) else { return }
        try? rememberSecret(nil, for: account.secretKey)
        state.mailAccounts.removeAll { $0.id == id }
        save()
    }

    /// Sends an email draft from one of the person's mailboxes. Called only from the person's
    /// own click on Send: that click is the approval. Nil when it went, else what went wrong.
    public func sendDraft(_ messageID: UUID, of agentID: UUID, from accountID: UUID) async -> String? {
        guard let draft = message(messageID, in: agentID)?.draft, draft.kind == .email else { return "There is no email to send." }
        guard let account = rest.mailAccounts.first(where: { $0.id == accountID }) else { return MailError.noAccount.localizedDescription }
        let recipients = draft.to + draft.cc
        guard !draft.to.isEmpty else { return MailError.noRecipient.localizedDescription }
        let domain = account.address.split(separator: "@").last.map(String.init) ?? "muster.local"
        let text = MailMessage.render(
            from: account, to: draft.to, cc: draft.cc, subject: draft.subject, body: draft.body,
            date: clock(), id: "\(UUID().uuidString)@\(domain)"
        )
        do {
            try await sendMail(account, cachedSecret(account.secretKey) ?? "", recipients, text)
        } catch {
            diagnostics.record(.mail, "\(account.host):\(account.port): \(error.localizedDescription)", at: clock())
            return error.localizedDescription
        }
        updateDraft(messageID, of: agentID) { draft in
            draft.status = .sent
            draft.sentFrom = account.address
        }
        return nil
    }

    static let draftTools: [ToolSpec] = [
        ToolSpec(
            name: "draft_email",
            description: "Write an email for the person to send. It appears as a card they can edit, then send from their own mailbox or open in Mail; you never send it yourself.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "to": .object(["type": .string("array"), "items": .object(["type": .string("string")]), "description": .string("Email addresses.")]),
                    "cc": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
                    "subject": .object(["type": .string("string")]),
                    "body": .object(["type": .string("string"), "description": .string("The email, plain text, signed as the person.")]),
                ]),
                "required": .array([.string("body")]),
            ])
        ),
        ToolSpec(
            name: "draft_message",
            description: "Draft a message for the person to review and copy. For X use channel X, one call per post or reply. Never sends.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "channel": .object(["type": .string("string"), "description": .string("Destination, e.g. X or a Slack channel.")]),
                    "reply_to_url": .object(["type": .string("string"), "description": .string("For replies on X only, the verified https://x.com/handle/status/ID URL.")]),
                    "source_excerpt": .object(["type": .string("string"), "description": .string("Optional excerpt from that original post. Never invent it.")]),
                    "body": .object(["type": .string("string")]),
                ]),
                "required": .array([.string("body")]),
            ])
        ),
    ]
}
