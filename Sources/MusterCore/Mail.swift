import Foundation

/// The person's own mailbox for sending (a company address like contacto@example.com): its
/// server and login. The password is in the Keychain under `secretKey`, never in state.
public struct MailAccount: Codable, Identifiable, Equatable, Sendable {
    /// What the connection really needs: 587 and 25 only ever speak STARTTLS, 465 only SSL/TLS,
    /// whatever was picked. Other ports keep the choice.
    public var effectiveSecurity: Security {
        switch port {
        case 587, 25: .startTLS
        case 465: .ssl
        default: security
        }
    }

    public enum Security: String, Codable, CaseIterable, Sendable {
        /// TLS from the first byte, usually port 465.
        case ssl
        /// Plain first, then upgraded with STARTTLS, usually port 587. Sending without TLS is not offered.
        case startTLS

        public var title: String {
            switch self {
            case .ssl: "SSL/TLS"
            case .startTLS: "STARTTLS"
            }
        }
    }

    public var id: UUID
    public var address: String
    /// How the person signs: "Marta from Example". Empty sends the address alone.
    public var name: String
    public var host: String
    public var port: Int
    public var security: Security
    /// Most servers take the address; some want another login.
    public var username: String

    public init(
        id: UUID = UUID(), address: String, name: String, host: String, port: Int,
        security: Security, username: String? = nil
    ) {
        self.id = id
        self.address = address
        self.name = name
        self.host = host
        self.port = port
        self.security = security
        self.username = username ?? address
    }

    public var secretKey: String { "mail.\(id.uuidString)" }
}

/// Servers people use, filled in so the person only types their address and password.
public enum MailServerPreset: String, CaseIterable, Sendable {
    case google, microsoft, icloud, zoho, ionos, ovh, hostinger, custom

    public var title: String {
        switch self {
        case .google: "Google Workspace or Gmail"
        case .microsoft: "Microsoft 365 or Outlook"
        case .icloud: "iCloud Mail"
        case .zoho: "Zoho Mail"
        case .ionos: "IONOS"
        case .ovh: "OVHcloud"
        case .hostinger: "Hostinger"
        case .custom: "Another server"
        }
    }

    public var host: String {
        switch self {
        case .google: "smtp.gmail.com"
        case .microsoft: "smtp.office365.com"
        case .icloud: "smtp.mail.me.com"
        case .zoho: "smtp.zoho.eu"
        case .ionos: "smtp.ionos.es"
        case .ovh: "ssl0.ovh.net"
        case .hostinger: "smtp.hostinger.com"
        case .custom: ""
        }
    }

    public var port: Int { security == .ssl ? 465 : 587 }

    public var security: MailAccount.Security {
        switch self {
        // IONOS documents 587 with STARTTLS for sending.
        case .microsoft, .icloud, .ionos: .startTLS
        default: .ssl
        }
    }

    /// What the password field needs, where it is not the usual one.
    public var passwordHint: String? {
        switch self {
        case .google: "An app password from myaccount.google.com/apppasswords (two-step verification must be on)."
        case .icloud: "An app-specific password from account.apple.com."
        case .microsoft: "Your password, or an app password if your organization asks for one. SMTP sending must be allowed for the mailbox."
        case .zoho: "An app-specific password if two-factor sign-in is on."
        case .ionos: "The mailbox's own password, set in IONOS under Email. IONOS has no sign-in for other apps."
        default: nil
        }
    }

    /// A first guess from the address, for the common free mailboxes.
    public static func guess(for address: String) -> MailServerPreset? {
        let domain = address.split(separator: "@").last.map { $0.lowercased() } ?? ""
        switch domain {
        case "gmail.com", "googlemail.com": return .google
        case "outlook.com", "hotmail.com", "live.com", "msn.com": return .microsoft
        case "icloud.com", "me.com", "mac.com": return .icloud
        case "zoho.com", "zohomail.com", "zohomail.eu": return .zoho
        default: return nil
        }
    }
}

/// One plain-text email as the standard has it: CRLF lines, non-ASCII headers as encoded words,
/// and the body in base64 so any language and line length goes through.
public enum MailMessage {
    public static func render(
        from account: MailAccount, to: [String], cc: [String], subject: String, body: String,
        date: Date, id: String
    ) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        let clean = { (text: String) in text.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "") }
        let safeAddress = clean(account.address)
        let safeName = clean(account.name)
        let from = safeName.isEmpty ? safeAddress : "\(word(safeName)) <\(safeAddress)>"
        var headers = [
            "From: \(from)",
            "To: \(to.map(clean).joined(separator: ", "))",
        ]
        if !cc.isEmpty { headers.append("Cc: \(cc.map(clean).joined(separator: ", "))") }
        headers += [
            "Subject: \(word(clean(subject)))",
            "Date: \(format.string(from: date))",
            "Message-ID: <\(id)>",
            "MIME-Version: 1.0",
            "Content-Type: text/plain; charset=UTF-8",
            "Content-Transfer-Encoding: base64",
        ]
        let text = body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
        let encoded = Data(text.utf8).base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
        return headers.joined(separator: "\r\n") + "\r\n\r\n" + encoded + "\r\n"
    }

    /// ASCII stays as it is; anything else becomes `=?UTF-8?B?…?=`.
    static func word(_ text: String) -> String {
        text.allSatisfy { $0.isASCII } ? text : "=?UTF-8?B?\(Data(text.utf8).base64EncodedString())?="
    }
}

public enum MailError: Error, LocalizedError, Equatable {
    case noRecipient
    case noAccount
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .noRecipient: "Add who it goes to first."
        case .noAccount: "Add a mail account in Settings ▸ Mail first."
        case let .failed(message): message
        }
    }
}

/// Sends through the Mac's own curl, which speaks SMTP with TLS. The login goes in a file only
/// this user can read, removed right after, so it never shows in a process list.
public enum SMTPSender {
    public static func send(account: MailAccount, password: String, recipients: [String], message: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("muster-mail-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = directory.appendingPathComponent("login")
        let clean = { (text: String) in text.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "") }
        let quoted = { (text: String) in clean(text).replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
        try "user = \"\(quoted(account.username)):\(quoted(password))\"\n".write(to: config, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
        let mail = directory.appendingPathComponent("message.eml")
        try message.write(to: mail, atomically: true, encoding: .utf8)

        let security = account.effectiveSecurity
        let scheme = security == .ssl ? "smtps" : "smtp"
        // The message is already written with CRLF line ends (see `MailMessage`); curl's --crlf
        // would double them and the body would vanish.
        var arguments = ["--silent", "--show-error", "--max-time", "60", "--config", config.path,
                         "--url", "\(scheme)://\(clean(account.host)):\(account.port)", "--mail-from", clean(account.address)]
        if security == .startTLS { arguments.append("--ssl-reqd") }
        for recipient in recipients { arguments += ["--mail-rcpt", Self.envelopeAddress(clean(recipient))] }
        arguments += ["--upload-file", mail.path]

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            process.arguments = arguments
            let errors = Pipe()
            process.standardError = errors
            process.standardOutput = Pipe()
            process.terminationHandler = { finished in
                let said = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if finished.terminationStatus == 0 {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: MailError.failed(Self.explain(said, status: finished.terminationStatus)))
                }
            }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
    }

    /// Extracts the bare mailbox address for SMTP RCPT TO (`"Name <a@b.com>"` → `"a@b.com"`).
    static func envelopeAddress(_ recipient: String) -> String {
        if let open = recipient.lastIndex(of: "<"), let close = recipient[open...].firstIndex(of: ">") {
            let inside = recipient[recipient.index(after: open)..<close].trimmingCharacters(in: .whitespacesAndNewlines)
            if !inside.isEmpty { return inside }
        }
        return recipient.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// curl's words, turned into what the person can act on.
    static func explain(_ said: String, status: Int32) -> String {
        switch status {
        case 67: return "The server refused the login. Check the password (many providers need an app password)."
        case 6, 7: return "Could not reach the mail server. Check its address and port."
        case 35, 60: return "The secure connection failed. Try the other security setting or port."
        case 28: return "The mail server took too long to answer."
        case 55, 56: return "The mail server closed the connection. Check the port and security (587 goes with STARTTLS, 465 with SSL/TLS)."
        default: return said.isEmpty ? "Sending failed (curl \(status))." : said.replacingOccurrences(of: "curl: ", with: "")
        }
    }
}
