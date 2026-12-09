import Foundation

/// Google: the person's own client, its apps, and the tools that read and write them (ADR 0021).
extension AppModel {
    // MARK: Google accounts

    /// Every account signed in through the person's client, theirs first.
    public var googleAccounts: [GoogleAccount] { rest.google?.accounts ?? [] }

    /// The account a teammate reads and writes: the one picked for it, or the first.
    public func googleAccount(for agent: Agent) -> GoogleAccount? {
        googleAccounts.first { $0.id == agent.googleAccountID } ?? googleAccounts.first
    }

    public func isGoogleOn(_ app: GoogleApp, in accountID: UUID) -> Bool {
        googleAccounts.first { $0.id == accountID }?.isOn(app) == true
    }

    /// Switches an app on for one account. Returns false when sign-in has not granted it yet, so
    /// the caller can ask again.
    @discardableResult
    public func setGoogle(_ app: GoogleApp, on: Bool, in accountID: UUID) -> Bool {
        updateGoogleAccount(accountID) { account in
            account.apps.removeAll { $0 == app }
            if on { account.apps.append(app) }
        }
        return !on || isGoogleOn(app, in: accountID)
    }

    /// A new account, not signed in yet, so its apps can be chosen before Google is asked.
    @discardableResult
    public func addGoogleAccount() -> GoogleAccount {
        var link = rest.google ?? GoogleLink()
        let account = GoogleAccount()
        link.accounts.append(account)
        state.google = link
        save()
        return account
    }

    public func renameGoogleAccount(_ accountID: UUID, to label: String) {
        updateGoogleAccount(accountID) { $0.label = label.trimmingCharacters(in: .whitespaces) }
    }

    /// Signs the account out and forgets it; teammates that read it go back to the first.
    public func removeGoogleAccount(_ accountID: UUID) {
        guard let account = googleAccounts.first(where: { $0.id == accountID }) else { return }
        forgetGoogleTokens(account)
        state.google?.accounts.removeAll { $0.id == accountID }
        for index in rest.agents.indices where rest.agents[index].googleAccountID == accountID {
            state.agents[index].googleAccountID = nil
        }
        save()
    }

    /// Which account a teammate reads; nil is the first.
    public func setGoogleAccount(_ accountID: UUID?, for agentID: UUID) {
        guard let index = rest.agents.firstIndex(where: { $0.id == agentID }) else { return }
        state.agents[index].googleAccountID = accountID == googleAccounts.first?.id ? nil : accountID
        save()
    }

    public func setGoogleClientID(_ value: String) {
        var link = rest.google ?? GoogleLink()
        link.clientID = value.trimmingCharacters(in: .whitespacesAndNewlines)
        state.google = link
        save()
    }

    public func setGoogleClientSecret(_ value: String) throws {
        try rememberSecret(value.trimmingCharacters(in: .whitespacesAndNewlines), for: GoogleLink.secretKey)
    }

    public func googleClientSecret() -> String { cachedSecret(GoogleLink.secretKey) ?? "" }

    /// Sends the person to Google in the browser, with its account chooser, for the apps switched
    /// on in this account. Tokens go to the Keychain under the account's own key. An address that
    /// is already another account here is refused, so one mailbox is never two accounts.
    public func signInToGoogle(_ accountID: UUID, open: @escaping @Sendable (URL) -> Void) async -> String? {
        guard let link = rest.google, let account = link.accounts.first(where: { $0.id == accountID }) else {
            return "That account is no longer here."
        }
        do {
            let receiver = try await LoopbackReceiver.start(path: "")
            let result = try await GoogleSignIn(fetch: oauthFetch).run(
                clientID: link.clientID, secret: googleClientSecret(), scopes: account.apps.flatMap(\.scopes),
                redirect: receiver.redirect, open: { open($0) },
                waitForCallback: { try await receiver.waitForCallback() }, now: clock()
            )
            if let other = googleAccounts.first(where: { $0.id != accountID && $0.email == result.email }) {
                return "\(result.email) is already here as \(other.name). Choose another account in Google's window."
            }
            try store(result.secrets, for: account)
            updateGoogleAccount(accountID) { saved in
                saved.email = result.email
                saved.scopes = result.scopes
            }
            return nil
        } catch is CancellationError {
            return "Sign-in was cancelled."
        } catch {
            diagnostics.record(.signIn, redactedSecrets(error.localizedDescription), at: clock())
            return error.localizedDescription
        }
    }

    public func signOutOfGoogle(_ accountID: UUID) {
        guard let account = googleAccounts.first(where: { $0.id == accountID }) else { return }
        forgetGoogleTokens(account)
        updateGoogleAccount(accountID) { saved in
            saved.email = nil
            saved.scopes = []
        }
    }

    private func updateGoogleAccount(_ accountID: UUID, _ change: (inout GoogleAccount) -> Void) {
        guard var link = rest.google, let index = link.accounts.firstIndex(where: { $0.id == accountID }) else { return }
        change(&link.accounts[index])
        state.google = link
        save()
    }

    private func forgetGoogleTokens(_ account: GoogleAccount) {
        googleRefreshTasks[account.id]?.cancel()
        googleRefreshTasks[account.id] = nil
        try? rememberSecret(nil, for: account.tokenKey)
    }

    /// What a teammate is told about its Google account, when any of its apps are on.
    func googleNote(for agent: Agent) -> String? {
        guard let account = googleAccount(for: agent) else { return nil }
        let apps = GoogleApp.allCases.filter(account.isOn)
        guard !apps.isEmpty else { return nil }
        // With one account it is simply the person's; with more, the teammate is told whose.
        let whose = googleAccounts.count > 1
            ? "the Google account \(account.name) (\(account.email ?? ""))"
            : "\(userName)'s Google account"
        return """
        You can use \(Self.englishList(apps.map(\.name))) on \(whose). \
        Reading is free. Creating a draft, an event or a sheet row shows \(userName) a card first, \
        and nothing is sent on anyone's behalf. Write dates like 2026-11-04T10:00 in local time.
        """
    }

    /// The tools for the apps on in a teammate's Google account.
    func googleTools(for agent: Agent) -> [ToolSpec] {
        let account = googleAccount(for: agent)
        func isOn(_ app: GoogleApp) -> Bool { account?.isOn(app) == true }
        func spec(
            _ name: String, _ description: String, _ properties: [String: (String, String)],
            required: [String], mayRunInParallel: Bool = false
        ) -> ToolSpec {
            ToolSpec(name: name, description: description, parameters: .object([
                "type": .string("object"),
                "properties": .object(properties.mapValues { type, about in
                    .object(["type": .string(type), "description": .string(about)])
                }),
                "required": .array(required.map(JSONValue.string)),
            ]), mayRunInParallel: mayRunInParallel)
        }
        var tools: [ToolSpec] = []
        if isOn(.gmail) {
            tools.append(spec("gmail_search", "Search the person's Gmail. Returns id, from and subject.", [
                "query": ("string", "A Gmail search, e.g. newer_than:7d."),
            ], required: ["query"], mayRunInParallel: true))
            tools.append(spec("gmail_read", "Read one message by the id gmail_search returned.", [
                "id": ("string", "The message id."),
            ], required: ["id"], mayRunInParallel: true))
            tools.append(spec("gmail_draft", "Save a draft in Gmail after the person approves. It does not send.", [
                "to": ("string", "The recipient."),
                "subject": ("string", "The subject."),
                "body": ("string", "The message."),
            ], required: ["to", "subject", "body"]))
        }
        if isOn(.calendar) {
            tools.append(spec("gcal_events", "List events on the person's primary Google Calendar.", [
                "from": ("string", "Start, e.g. 2026-11-04. Defaults to today."),
                "to": ("string", "End. Defaults to a week after the start."),
            ], required: [], mayRunInParallel: true))
            tools.append(spec("gcal_add", "Add an event to Google Calendar after the person approves.", [
                "title": ("string", "What it is."),
                "start": ("string", "When it starts, e.g. 2026-11-04T10:00."),
                "end": ("string", "When it ends; an hour later if left out."),
                "location": ("string", "Where, if anywhere."),
            ], required: ["title", "start"]))
        }
        if isOn(.drive) {
            tools.append(spec("drive_search", "Search the person's Google Drive by name.", [
                "query": ("string", "Part of a file name."),
            ], required: ["query"], mayRunInParallel: true))
            tools.append(spec("drive_read", "Read a Drive file by id. A Doc or Sheet is read as text.", [
                "id": ("string", "The file id."),
            ], required: ["id"], mayRunInParallel: true))
        }
        if isOn(.docs) {
            tools.append(spec("docs_read", "Read a Google Doc by id.", [
                "id": ("string", "The document id."),
            ], required: ["id"], mayRunInParallel: true))
        }
        if isOn(.sheets) {
            tools.append(spec("sheets_read", "Read cells from a Google Sheet.", [
                "id": ("string", "The spreadsheet id."),
                "range": ("string", "A range like Sheet1!A1:C10. Defaults to A1:Z20."),
            ], required: ["id"], mayRunInParallel: true))
            tools.append(spec("sheets_append", "Add rows to a Google Sheet after the person approves.", [
                "id": ("string", "The spreadsheet id."),
                "range": ("string", "Where to add, e.g. Sheet1!A1."),
                "values": ("string", "Rows separated by newlines, cells by tabs."),
            ], required: ["id", "values"]))
        }
        return tools
    }

    func useGoogle(_ call: ToolCall, as agent: Agent) async -> String {
        struct Arguments: Decodable {
            let query: String?, id: String?, to: String?, subject: String?, body: String?
            let from: String?, title: String?, start: String?, end: String?, location: String?
            let range: String?, values: String?
        }
        guard let arguments = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)) else {
            return "The arguments were not valid JSON."
        }
        let app: GoogleApp
        switch call.name {
        case "gmail_search", "gmail_read", "gmail_draft": app = .gmail
        case "gcal_events", "gcal_add": app = .calendar
        case "drive_search", "drive_read": app = .drive
        case "docs_read": app = .docs
        default: app = .sheets
        }
        guard let account = googleAccount(for: agent), account.isOn(app) else {
            return "\(app.name) is off. Ask \(userName) to switch it on in Settings ▸ Google."
        }

        let readable = MacAppDates.readable
        let subject: String
        var pending: (() async throws -> String)?
        let api = googleClient(account)
        switch call.name {
        case "gmail_draft":
            guard let to = arguments.to, let title = arguments.subject, let body = arguments.body else {
                return "gmail_draft needs to, subject and body."
            }
            subject = "Draft to \(to): \(title)"
            pending = { try await api.draftMail(to: to, subject: title, body: body) }
        case "gcal_add":
            guard let title = arguments.title, let startText = arguments.start, let start = MacAppDates.parse(startText) else {
                return "gcal_add needs a title and a start like 2026-11-04T10:00."
            }
            let allDay = startText.count == 10
            let end = arguments.end.flatMap { MacAppDates.parse($0) }
                ?? (allDay ? Calendar.current.date(byAdding: .day, value: 1, to: start)! : start.addingTimeInterval(3600))
            subject = "Add “\(title)” on \(readable(start, !allDay, .current))"
            pending = { try await api.addEvent(title: title, start: start, end: end, allDay: allDay, location: arguments.location) }
        case "sheets_append":
            guard let id = arguments.id, let values = arguments.values, !values.isEmpty else {
                return "sheets_append needs an id and values."
            }
            let rows = values.split(separator: "\n", omittingEmptySubsequences: false).map { row in
                row.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            }
            subject = "Add \(rows.count) rows to a sheet"
            pending = { try await api.appendSheet(id, range: arguments.range ?? "A1", values: rows) }
        case "gmail_search":
            guard let query = arguments.query, !query.isEmpty else { return "gmail_search needs a query." }
            subject = "Searched Gmail for “\(query)”"
        case "gmail_read":
            guard let id = arguments.id, !id.isEmpty else { return "gmail_read needs an id." }
            subject = "Read a Gmail message"
        case "gcal_events":
            subject = "Looked at Google Calendar"
        case "drive_search":
            guard let query = arguments.query, !query.isEmpty else { return "drive_search needs a query." }
            subject = "Searched Drive for “\(query)”"
        case "drive_read":
            guard let id = arguments.id, !id.isEmpty else { return "drive_read needs an id." }
            subject = "Read a Drive file"
        case "docs_read":
            guard let id = arguments.id, !id.isEmpty else { return "docs_read needs an id." }
            subject = "Read a Google Doc"
        default:
            guard let id = arguments.id, !id.isEmpty else { return "sheets_read needs an id." }
            subject = "Read a Google Sheet"
        }

        // With more than one account, every card says whose it touches.
        let place = googleAccounts.count > 1 ? "\(app.name) · \(account.name)" : app.name
        guard let card = await showCard(Activity(
            kind: .google, subject: subject, app: place,
            arguments: pending == nil ? nil : Self.readableArguments(call.arguments)
        ), to: agent.id, asking: pending != nil) else { return saidNo }
        do {
            let output: String
            if let pending {
                output = try await pending()
            } else {
                let rangeStart = arguments.from.flatMap { MacAppDates.parse($0) } ?? Calendar.current.startOfDay(for: clock())
                let rangeEnd = arguments.to.flatMap { MacAppDates.parse($0) } ?? rangeStart.addingTimeInterval(7 * 86_400)
                switch call.name {
                case "gmail_search": output = try await api.searchMail(arguments.query ?? "")
                case "gmail_read": output = try await api.readMail(arguments.id ?? "")
                case "gcal_events": output = try await api.events(from: rangeStart, to: rangeEnd)
                case "drive_search": output = try await api.searchDrive(arguments.query ?? "")
                case "drive_read": output = try await api.readDrive(arguments.id ?? "")
                case "docs_read": output = try await api.readDoc(arguments.id ?? "")
                default: output = try await api.readSheet(arguments.id ?? "", range: arguments.range ?? "A1:Z20")
                }
            }
            settle(card.id, of: agent.id, .done, output: output)
            return output
        } catch {
            settle(card.id, of: agent.id, .failed, output: error.localizedDescription)
            return "Failed: \(error.localizedDescription)"
        }
    }

    private func googleClient(_ account: GoogleAccount) -> any GoogleAPI {
        if let googleAPI { return googleAPI(account) }
        let accountID = account.id
        return SystemGoogle(token: { [weak self] in
            guard let self else { throw GoogleError.denied("Not signed in.") }
            return try await self.googleAccessToken(accountID)
        }, fetch: oauthFetch)
    }

    private func googleAccessToken(_ accountID: UUID) async throws -> String {
        if let existing = googleRefreshTasks[accountID] { return try await existing.value }
        guard let clientID = rest.google?.clientID,
              let account = googleAccounts.first(where: { $0.id == accountID }), account.isSignedIn,
              let stored = loadGoogleSecrets(account) else {
            throw GoogleError.denied("Not signed in.")
        }
        if stored.expiresAt.timeIntervalSince(clock()) < 60 {
            let secret = googleClientSecret()
            let task = Task<String, Error> { @MainActor in
                let renewed = try await GoogleSignIn(fetch: oauthFetch).refresh(
                    stored, clientID: clientID, secret: secret, now: clock()
                )
                try store(renewed, for: account)
                return renewed.accessToken
            }
            googleRefreshTasks[accountID] = task
            defer { googleRefreshTasks[accountID] = nil }
            return try await task.value
        }
        return stored.accessToken
    }

    private func loadGoogleSecrets(_ account: GoogleAccount) -> GoogleSecrets? {
        guard let text = cachedSecret(account.tokenKey), let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(GoogleSecrets.self, from: data)
    }

    func store(_ secrets: GoogleSecrets, for account: GoogleAccount) throws {
        let data = try JSONEncoder().encode(secrets)
        try rememberSecret(String(data: data, encoding: .utf8), for: account.tokenKey)
    }
}
