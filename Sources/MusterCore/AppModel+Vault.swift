import Foundation

/// The vault: logins, cards and addresses, kept in the Keychain and filled only where they belong
/// (ADR 0026, ADR 0031, ADR 0035).
extension AppModel {
    // MARK: Vault

    public var logins: [VaultLogin] { rest.logins }

    /// Saves a login the person typed. The password goes to the Keychain, never to the state file.
    @discardableResult
    public func saveLogin(site: String, username: String, password: String) throws -> VaultLogin {
        guard let host = VaultLogin.host(site) else { throw DesktopError.failed("“\(site)” is not a site, like bank.example.com.") }
        let username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !username.isEmpty, !password.isEmpty else { throw DesktopError.failed("A login needs a username and a password.") }
        // One login per site and username: saving again replaces the password.
        let login = rest.logins.first { $0.site == host && $0.username == username } ?? VaultLogin(site: host, username: username)
        try secrets.setSecret(password, for: login.secretKey)
        if !state.logins.contains(where: { $0.id == login.id }) { state.logins.append(login) }
        save()
        return login
    }

    public func deleteLogin(_ id: UUID) {
        guard let login = rest.logins.first(where: { $0.id == id }) else { return }
        try? secrets.setSecret(nil, for: login.secretKey)
        state.logins.removeAll { $0.id == id }
        save()
    }

    public var cards: [VaultCard] { rest.cards }
    public var addresses: [VaultAddress] { rest.addresses }

    /// Saves a card the person typed in Settings. Number and code go to the Keychain.
    @discardableResult
    public func saveCard(name: String, number: String, expiry: String, code: String, sites: [String]) throws -> VaultCard {
        let digits = number.filter(\.isNumber)
        guard VaultCard.isNumber(number) else { throw DesktopError.failed("That card number doesn't look right. Check the digits.") }
        guard let expiry = VaultCard.expiry(expiry) else { throw DesktopError.failed("The expiry is a month and a year, like 04/27.") }
        let code = code.filter(\.isNumber)
        guard (3...4).contains(code.count) else { throw DesktopError.failed("The security code is 3 or 4 digits.") }
        let card = VaultCard(
            name: name.trimmingCharacters(in: .whitespaces).isEmpty ? "Card" : name.trimmingCharacters(in: .whitespaces),
            last4: String(digits.suffix(4)), expiry: expiry, sites: sites
        )
        guard !card.sites.isEmpty else { throw DesktopError.failed("Name at least one site where this card may be used.") }
        let secret = try JSONEncoder().encode(VaultCard.Secret(number: digits, code: code))
        try secrets.setSecret(String(decoding: secret, as: UTF8.self), for: card.secretKey)
        state.cards.append(card)
        save()
        return card
    }

    /// Saves an address: label and town in state, every line in the Keychain.
    @discardableResult
    public func saveAddress(label: String, lines: VaultAddress.Lines) throws -> VaultAddress {
        let trim = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !trim(lines.street).isEmpty, !trim(lines.city).isEmpty else {
            throw DesktopError.failed("An address needs at least a street and a town.")
        }
        let address = VaultAddress(label: trim(label).isEmpty ? "Home" : trim(label), city: trim(lines.city))
        let secret = try JSONEncoder().encode(lines)
        try secrets.setSecret(String(decoding: secret, as: UTF8.self), for: address.secretKey)
        state.addresses.append(address)
        save()
        return address
    }

    public func deleteAddress(_ id: UUID) {
        guard let address = rest.addresses.first(where: { $0.id == id }) else { return }
        try? secrets.setSecret(nil, for: address.secretKey)
        state.addresses.removeAll { $0.id == id }
        save()
    }

    public func deleteCard(_ id: UUID) {
        guard let card = rest.cards.first(where: { $0.id == id }) else { return }
        try? secrets.setSecret(nil, for: card.secretKey)
        state.cards.removeAll { $0.id == id }
        save()
    }

    /// The person filled the form on a request card: save it and let the teammate go on.
    public func answerLoginRequest(_ cardID: UUID, site: String, username: String, password: String) throws {
        let login = try saveLogin(site: site, username: username, password: password)
        for index in conversations.conversations.indices {
            if let row = conversations.conversations[index].messages.firstIndex(where: { $0.id == cardID }) {
                state.conversations[index].messages[row].activity?.output = "Saved for \(login.site) as \(login.username)."
            }
        }
        resolveApproval(cardID, approve: true)
    }

    static let vaultTools: [ToolSpec] = [
        ToolSpec(
            name: "list_addresses",
            description: "List the addresses the person saved in Muster's vault: label and town. The lines are never shown to you.",
            parameters: .object(["type": .string("object"), "properties": .object([:])])
        ),
        ToolSpec(
            name: "fill_address",
            description: "Fill a saved address into a form from your latest look at an app, after the person approves. Give a ref for each field the form has; it never submits the form.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "app": .object(["type": .string("string")]),
                    "address": .object(["type": .string("string"), "description": .string("The address's label, like Home.")]),
                    "name_ref": .object(["type": .string("string")]),
                    "street_ref": .object(["type": .string("string")]),
                    "postal_code_ref": .object(["type": .string("string")]),
                    "city_ref": .object(["type": .string("string")]),
                    "region_ref": .object(["type": .string("string")]),
                    "country_ref": .object(["type": .string("string")]),
                    "phone_ref": .object(["type": .string("string")]),
                ]),
                "required": .array([.string("app"), .string("address")]),
            ])
        ),
        ToolSpec(
            name: "list_logins",
            description: "List the logins the person saved in Muster's vault: site and username. Passwords are never shown to you.",
            parameters: .object(["type": .string("object"), "properties": .object([:])])
        ),
        ToolSpec(
            name: "ask_for_login",
            description: "Ask the person to save a login for a site. They type it into a form in the chat; you only learn that it was saved and the username.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "site": .object(["type": .string("string"), "description": .string("The site, like bank.example.com.")]),
                    "reason": .object(["type": .string("string")]),
                ]),
                "required": .array([.string("site")]),
            ])
        ),
        ToolSpec(
            name: "list_cards",
            description: "List the cards the person saved: a name, the last four digits and the sites each may be used on. Numbers are never shown to you.",
            parameters: .object(["type": .string("object"), "properties": .object([:])])
        ),
        ToolSpec(
            name: "fill_card",
            description: "Fill a saved card into a payment form from your latest look at a browser, after the person approves. Only on one of the card's sites. It never pays: pressing the pay button is a separate click_in_app step.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "app": .object(["type": .string("string")]),
                    "card": .object(["type": .string("string"), "description": .string("The card's name or last four digits.")]),
                    "number_ref": .object(["type": .string("string")]),
                    "expiry_ref": .object(["type": .string("string"), "description": .string("A single MM/YY field, if there is one.")]),
                    "code_ref": .object(["type": .string("string")]),
                ]),
                "required": .array([.string("app"), .string("card"), .string("number_ref")]),
            ])
        ),
        ToolSpec(
            name: "fill_login",
            description: "Fill a saved login into the username and password fields from your latest look at a browser, after the person approves. It only works when the browser's address field shows the login's site.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "app": .object(["type": .string("string")]),
                    "site": .object(["type": .string("string")]),
                    "username": .object(["type": .string("string"), "description": .string("Optional username when more than one login is saved for this site.")]),
                    "username_ref": .object(["type": .string("string"), "description": .string("The username or email field's ref, e.g. e4.")]),
                    "password_ref": .object(["type": .string("string"), "description": .string("The password field's ref, e.g. e5.")]),
                ]),
                "required": .array([.string("app"), .string("site"), .string("username_ref"), .string("password_ref")]),
            ])
        ),
    ]

    func useVault(_ call: ToolCall, as agent: Agent) async -> String {
        guard rest.computerUse else { return "The vault works with Other apps. Ask \(userName) to switch it on in Settings ▸ Mac apps." }
        struct Arguments: Decodable {
            let app: String?, site: String?, username: String?, reason: String?, username_ref: String?, password_ref: String?
            let card: String?, number_ref: String?, expiry_ref: String?, code_ref: String?
        }
        let arguments = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8))

        switch call.name {
        case "list_addresses":
            return rest.addresses.isEmpty ? "No addresses saved. The person adds them in Settings ▸ Vault."
                : rest.addresses.map { "- \($0.label), in \($0.city)" }.joined(separator: "\n")
        case "fill_address":
            return await fillAddress(call, as: agent)
        case "list_cards":
            return rest.cards.isEmpty ? "No cards saved. The person adds them in Settings ▸ Vault."
                : rest.cards.map { "- \($0.name), ending \($0.last4), for \($0.sites.joined(separator: ", "))" }.joined(separator: "\n")
        case "fill_card":
            return await fillCard(arguments.map { ($0.app, $0.card, $0.number_ref, $0.expiry_ref, $0.code_ref) }, as: agent)
        case "list_logins":
            return rest.logins.isEmpty ? "No logins saved yet."
                : rest.logins.map { "- \($0.site) as \($0.username)" }.joined(separator: "\n")
        case "ask_for_login":
            guard let site = arguments?.site.flatMap(VaultLogin.host) else { return "ask_for_login needs a site, like bank.example.com." }
            guard let card = await showCard(
                Activity(kind: .loginRequest, subject: site, reason: arguments?.reason), to: agent.id, asking: true
            ) else {
                return "\(userName) did not save a login. Do not ask again in this answer."
            }
            let saved = message(card.id, in: agent.id)?.activity?.output ?? "Saved."
            updateMessage(card.id, in: agent.id) { $0.activity?.status = .done }
            return saved + " Fill it with fill_login once the sign-in page is open."
        default:
            return await fillLogin(arguments.map { ($0.app, $0.site, $0.username, $0.username_ref, $0.password_ref) }, as: agent)
        }
    }

    private func redactVault(_ text: String, secrets values: [String]) -> String {
        var clean = text
        for value in values where value.count >= 3 {
            clean = clean.replacingOccurrences(of: value, with: "•••")
        }
        return clean
    }

    /// Types a saved address into a form's fields after the person says Run. The card names
    /// which line goes to which field, never the lines themselves: they go from the Keychain to
    /// the tool, and the teammate never reads them.
    func fillAddress(_ call: ToolCall, as agent: Agent) async -> String {
        let object = (try? JSONSerialization.jsonObject(with: Data(call.arguments.utf8))) as? [String: Any] ?? [:]
        let app = (object["app"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        let wanted = (object["address"] as? String)?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        guard !app.isEmpty, !wanted.isEmpty else { return "fill_address needs the app and the address's label." }
        guard let address = rest.addresses.first(where: { $0.label.lowercased() == wanted }) else {
            return "There is no saved address called \(wanted). The person adds addresses in Settings ▸ Vault."
        }
        guard let window = looks[agent.id]?[app.lowercased()] else {
            return "Look at \(app) first with look_at_app: filling acts on the latest look."
        }
        looks[agent.id]?[app.lowercased()] = nil
        let fields: [(name: String, ref: String)] = VaultAddress.Lines.fields.compactMap { name in
            guard let text = object[name + "_ref"] as? String else { return nil }
            let ref = text.trimmingCharacters(in: CharacterSet(charactersIn: " []@"))
            return ref.isEmpty ? nil : (name, ref)
        }
        guard !fields.isEmpty, fields.allSatisfy({ window.controls[$0.ref] != nil }), Set(fields.map(\.ref)).count == fields.count else {
            return "Use different refs from your latest look at \(app), one per field you fill."
        }
        let shown = fields.map { "\($0.name.replacingOccurrences(of: "_", with: " ").capitalized) → \(window.controls[$0.ref] ?? $0.ref)" }
        guard let cardMessage = await showCard(Activity(
            kind: .fillAddress, subject: "\(address.label) (\(address.city))", app: app,
            arguments: shown.joined(separator: "\n")
        ), to: agent.id, asking: true) else {
            return "\(userName) said no. Do not fill it again; ask them, or use hand_over."
        }
        guard let stored = secrets.secret(for: address.secretKey),
              let lines = try? JSONDecoder().decode(VaultAddress.Lines.self, from: Data(stored.utf8)) else {
            return failComputer(cardMessage.id, agent.id, DesktopError.failed("\(address.label) is no longer in the Keychain."))
        }
        do {
            for field in fields where !lines.value(for: field.name).isEmpty {
                _ = try await desktop.act(.type(ref: window.qualified(field.ref), text: lines.value(for: field.name)))
            }
            settle(cardMessage.id, of: agent.id, .done, output: "Filled. Nothing was sent.")
            return "Filled \(address.label). Nothing was sent: look at \(app) again, and ask before submitting the form."
        } catch {
            let sensitive = VaultAddress.Lines.fields.map { lines.value(for: $0) }
            return failComputer(cardMessage.id, agent.id, DesktopError.failed(redactVault(error.localizedDescription, secrets: sensitive)))
        }
    }

    /// Types a saved card into a payment form, once the address field shows one of its sites and
    /// the person says Run. It fills; it never presses pay.
    func fillCard(
        _ arguments: (app: String?, card: String?, number: String?, expiry: String?, code: String?)?, as agent: Agent
    ) async -> String {
        let app = arguments?.app?.trimmingCharacters(in: .whitespaces) ?? ""
        let wanted = arguments?.card?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        guard !app.isEmpty, !wanted.isEmpty else { return "fill_card needs the app and the card." }
        guard let card = rest.cards.first(where: { $0.name.lowercased() == wanted || $0.last4 == wanted.filter(\.isNumber) }) else {
            return "There is no saved card called \(wanted). The person adds cards in Settings ▸ Vault."
        }
        guard let window = looks[agent.id]?[app.lowercased()] else {
            return "Look at \(app) first with look_at_app: filling acts on the latest look."
        }
        looks[agent.id]?[app.lowercased()] = nil
        guard let page = VaultLogin.pageHost(in: window.outline) else {
            return "\(app)'s address field could not be read, so the site cannot be checked. Use hand_over instead."
        }
        guard card.allowed(on: page) else {
            return "\(card.name) may only be used on \(card.sites.joined(separator: ", ")), and \(app) shows \(page). Ask the person; do not fill it."
        }
        func ref(_ text: String?) -> String? {
            guard let text else { return nil }
            let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: " []@"))
            return trimmed.isEmpty ? nil : trimmed
        }
        let fields = [("number", ref(arguments?.number)), ("expiry", ref(arguments?.expiry)), ("code", ref(arguments?.code))]
            .compactMap { name, ref in ref.map { (name, $0) } }
        guard fields.allSatisfy({ window.controls[$0.1] != nil }), Set(fields.map(\.1)).count == fields.count,
              fields.contains(where: { $0.0 == "number" }) else {
            return "Use different refs from your latest look at \(app) for the number, and the expiry and code if they are there."
        }
        let shown = fields.map { name, ref -> String in
            let value = switch name {
            case "number": "•••• \(card.last4)"
            case "expiry": card.expiry
            default: "•••"
            }
            return "\(value) → \(window.controls[ref] ?? ref)"
        }
        guard let cardMessage = await showCard(Activity(
            kind: .fillCard, subject: "\(card.name) ending \(card.last4)", app: app,
            arguments: shown.joined(separator: "\n")
        ), to: agent.id, asking: true) else {
            return "\(userName) said no. Do not fill it again; ask them, or use hand_over."
        }
        // Re-check the browser's live address bar after approval so a navigation while waiting
        // cannot redirect a payment card onto an unapproved site.
        if let live = try? await desktop.look(at: app) {
            guard let livePage = VaultLogin.pageHost(in: live.outline), card.allowed(on: livePage) else {
                return failComputer(cardMessage.id, agent.id, DesktopError.failed("\(app) is no longer on an approved site for \(card.name)."))
            }
        }
        guard let stored = secrets.secret(for: card.secretKey),
              let secret = try? JSONDecoder().decode(VaultCard.Secret.self, from: Data(stored.utf8)) else {
            return failComputer(cardMessage.id, agent.id, DesktopError.failed("\(card.name) is no longer in the Keychain."))
        }
        do {
            for (name, field) in fields {
                let value = switch name {
                case "number": secret.number
                case "expiry": card.expiry
                default: secret.code
                }
                _ = try await desktop.act(.type(ref: window.qualified(field), text: value))
            }
            settle(cardMessage.id, of: agent.id, .done, output: "Filled. Nothing was paid.")
            return "Filled \(card.name). Nothing was paid: look at \(app) again, and ask before pressing pay."
        } catch {
            return failComputer(
                cardMessage.id, agent.id,
                DesktopError.failed(redactVault(error.localizedDescription, secrets: [secret.number, secret.code]))
            )
        }
    }

    /// Types a saved login into two fields of the latest look, once the address field shows its
    /// site and the person says Run. The password goes from the Keychain to the tool directly.
    func fillLogin(_ arguments: (app: String?, site: String?, username: String?, user: String?, pass: String?)?, as agent: Agent) async -> String {
        let app = arguments?.app?.trimmingCharacters(in: .whitespaces) ?? ""
        guard let site = arguments?.site.flatMap(VaultLogin.host), !app.isEmpty else { return "fill_login needs the app and the site." }
        let wantedUser = arguments?.username?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let matching = rest.logins.filter { $0.site == site }
        let login = wantedUser.isEmpty
            ? matching.first
            : matching.first { $0.username.caseInsensitiveCompare(wantedUser) == .orderedSame }
        guard let login else {
            return wantedUser.isEmpty
                ? "There is no saved login for \(site). Ask for one with ask_for_login."
                : "There is no saved login for \(site) as \(wantedUser)."
        }
        guard let window = looks[agent.id]?[app.lowercased()] else {
            return "Look at \(app) first with look_at_app: filling acts on the latest look."
        }
        looks[agent.id]?[app.lowercased()] = nil
        guard let page = VaultLogin.pageHost(in: window.outline) else {
            return "\(app)'s address field could not be read, so the site cannot be checked. Use hand_over instead."
        }
        guard login.belongs(to: page) else {
            return "\(app) shows \(page), not \(login.site). A login is only filled on its own site."
        }
        func ref(_ text: String?) -> String { (text ?? "").trimmingCharacters(in: CharacterSet(charactersIn: " []@")) }
        let (user, pass) = (ref(arguments?.user), ref(arguments?.pass))
        guard let userField = window.controls[user], let passField = window.controls[pass], user != pass else {
            return "Use two different refs from your latest look at \(app): the username field and the password field."
        }
        guard let card = await showCard(Activity(
            kind: .fillLogin, subject: login.site, app: app,
            arguments: "\(login.username) → \(userField)\n•••••••• → \(passField)"
        ), to: agent.id, asking: true) else {
            return "\(userName) said no. Do not fill it again; ask them, or use hand_over."
        }
        if let live = try? await desktop.look(at: app) {
            guard let livePage = VaultLogin.pageHost(in: live.outline), login.belongs(to: livePage) else {
                return failComputer(card.id, agent.id, DesktopError.failed("\(app) is no longer on \(login.site)."))
            }
        }
        guard let password = secrets.secret(for: login.secretKey) else {
            return failComputer(card.id, agent.id, DesktopError.failed("The password for \(login.site) is no longer in the Keychain."))
        }
        do {
            _ = try await desktop.act(.type(ref: window.qualified(user), text: login.username))
            _ = try await desktop.act(.type(ref: window.qualified(pass), text: password))
            settle(card.id, of: agent.id, .done, output: "Filled.")
            return "Filled the login for \(login.site). Look at \(app) again before the next step."
        } catch {
            return failComputer(
                card.id, agent.id,
                DesktopError.failed(redactVault(error.localizedDescription, secrets: [password]))
            )
        }
    }
}
