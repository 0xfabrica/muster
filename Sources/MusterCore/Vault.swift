import Foundation

/// A login the person saved. The password is in the Keychain under `secretKey`; nothing a model
/// reads ever holds it (ADR 0026).
public struct VaultLogin: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    /// The site it belongs to, as a bare host: "bank.example.com".
    public var site: String
    public var username: String
    public var createdAt: Date

    public init(id: UUID = UUID(), site: String, username: String, createdAt: Date = .now) {
        self.id = id
        self.site = VaultLogin.host(site) ?? site.lowercased()
        self.username = username
        self.createdAt = createdAt
    }

    public var secretKey: String { "vault.\(id.uuidString)" }

    /// "https://www.Bank.example.com/login" → "bank.example.com". Nil when it is not a site.
    public static func host(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }
        // Refuse explicit non-HTTPS schemes (http:, javascript:, file:, data:) so vault secrets
        // are never matched against insecure or pseudo-URL address bar values.
        if trimmed.contains("://") {
            guard trimmed.hasPrefix("https://") else { return nil }
        } else if let colon = trimmed.firstIndex(of: ":"),
                  !trimmed[..<colon].contains("/"), !trimmed[..<colon].contains(".") {
            return nil
        }
        let withScheme = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let url = URL(string: withScheme), url.scheme == "https",
              var host = url.host, host.contains("."), !host.hasSuffix(".") else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    /// Whether a page's host is this login's site, or one of its subdomains.
    public func belongs(to pageHost: String) -> Bool {
        pageHost == site || pageHost.hasSuffix("." + site)
    }

    /// The site a browser window shows, read from its address field in a look. Only the field
    /// itself counts: a site named anywhere else on the page proves nothing.
    public static func pageHost(in outline: String) -> String? {
        for line in outline.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            let role = text.prefix { $0 != " " }.lowercased()
            guard ["textfield", "combobox", "searchfield", "textbox"].contains(role) else { continue }
            guard let open = text.firstIndex(of: "“"), let close = text[open...].firstIndex(of: "”") else { continue }
            let name = text[text.index(after: open)..<close].lowercased()
            guard ["address", "url", "location"].contains(where: { name.contains($0) }) else { continue }
            guard let equals = text.range(of: " = ") else { continue }
            var value = String(text[equals.upperBound...])
            // Drop a trailing ref the outline adds: "… [e3]".
            if let bracket = value.range(of: " [", options: .backwards) { value = String(value[..<bracket.lowerBound]) }
            if let host = host(value) { return host }
        }
        return nil
    }
}

/// A payment card the person saved. The number and the security code are in the Keychain under
/// `secretKey`; a model only ever sees the name, the last four digits and where it may be used.
public struct VaultCard: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    /// What the person calls it: "Work Visa".
    public var name: String
    public var last4: String
    /// MM/YY.
    public var expiry: String
    /// The only sites it is filled on, as bare hosts.
    public var sites: [String]
    public var createdAt: Date

    public init(id: UUID = UUID(), name: String, last4: String, expiry: String, sites: [String], createdAt: Date = .now) {
        self.id = id
        self.name = name
        self.last4 = last4
        self.expiry = expiry
        self.sites = sites.compactMap(VaultLogin.host)
        self.createdAt = createdAt
    }

    public var secretKey: String { "vault.card.\(id.uuidString)" }

    /// What the Keychain holds for it.
    struct Secret: Codable {
        var number: String
        var code: String
    }

    /// Whether the page is one of its sites, or a subdomain of one.
    public func allowed(on pageHost: String) -> Bool {
        sites.contains { pageHost == $0 || pageHost.hasSuffix("." + $0) }
    }

    /// Digits only, 12 to 19 of them, passing the Luhn check: a typo is caught before saving.
    public static func isNumber(_ text: String) -> Bool {
        let digits = text.filter { !$0.isWhitespace && $0 != "-" }
        guard (12...19).contains(digits.count), digits.allSatisfy(\.isNumber) else { return false }
        let sum = digits.reversed().enumerated().reduce(0) { total, item in
            var value = item.element.wholeNumberValue ?? 0
            if item.offset % 2 == 1 {
                value *= 2
                if value > 9 { value -= 9 }
            }
            return total + value
        }
        return sum % 10 == 0
    }

    /// "4/27", "04/2027" or "0427" → "04/27". Nil when it is not a month and a year.
    public static func expiry(_ text: String) -> String? {
        let digits = text.filter(\.isNumber)
        let parts = text.split(whereSeparator: { $0 == "/" || $0 == "-" || $0 == " " })
        let month: Int?, year: Int?
        if parts.count == 2 {
            month = Int(parts[0])
            year = Int(parts[1]).map { $0 % 100 }
        } else if digits.count == 4 {
            month = Int(digits.prefix(2))
            year = Int(digits.suffix(2))
        } else {
            return nil
        }
        guard let month, let year, (1...12).contains(month) else { return nil }
        return String(format: "%02d/%02d", month, year)
    }
}

/// An address the person saved once: its label and town are in state, the rest in the Keychain.
/// A teammate fills it into a form after a Run; it never sees the lines themselves.
public struct VaultAddress: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    /// What the person calls it: "Home", "Work".
    public var label: String
    /// The town, so a list can tell two addresses apart without showing the street.
    public var city: String
    public var createdAt: Date

    public init(id: UUID = UUID(), label: String, city: String, createdAt: Date = .now) {
        self.id = id
        self.label = label
        self.city = city
        self.createdAt = createdAt
    }

    public var secretKey: String { "vault.address.\(id.uuidString)" }

    /// The lines, as the Keychain holds them. Empty ones are left out of a form.
    public struct Lines: Codable, Equatable, Sendable {
        public var name = ""
        public var street = ""
        public var postalCode = ""
        public var city = ""
        public var region = ""
        public var country = ""
        public var phone = ""

        public init(name: String = "", street: String = "", postalCode: String = "", city: String = "", region: String = "", country: String = "", phone: String = "") {
            self.name = name
            self.street = street
            self.postalCode = postalCode
            self.city = city
            self.region = region
            self.country = country
            self.phone = phone
        }

        /// The fields a form can have, in the order they are filled.
        public static let fields = ["name", "street", "postal_code", "city", "region", "country", "phone"]

        public func value(for field: String) -> String {
            switch field {
            case "name": name
            case "street": street
            case "postal_code": postalCode
            case "city": city
            case "region": region
            case "country": country
            default: phone
            }
        }
    }
}
