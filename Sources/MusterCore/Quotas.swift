import Foundation

/// What is left on a provider's account, read from the provider's own documented endpoint with the
/// person's key (ADR 0043). Only providers that publish one are asked; the rest show nothing
/// rather than a guess.
public struct ProviderBalance: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Money left to spend.
        case remaining(Double, currency: String)
        /// Credit spent, and the key's limit when it has one.
        case spent(Double, limit: Double?)
    }

    public var kind: Kind
    public var seenAt: Date

    public init(kind: Kind, seenAt: Date) {
        self.kind = kind
        self.seenAt = seenAt
    }

    /// The figure the person reads: "¥110.00 left", "$4.20 of $10 used".
    public var line: String {
        switch kind {
        case let .remaining(amount, currency):
            return "\(Self.money(amount, currency: currency)) left"
        case let .spent(spent, limit):
            guard let limit else { return "\(Self.money(spent, currency: "USD")) used" }
            return "\(Self.money(spent, currency: "USD")) of \(Self.money(limit, currency: "USD")) used"
        }
    }

    static func money(_ amount: Double, currency: String) -> String {
        let format = FloatingPointFormatStyle<Double>.Currency(code: currency.uppercased()).precision(.fractionLength(2))
        return amount.formatted(format)
    }
}

public enum BalanceCheck {
    /// The documented balance endpoint for a provider, or nil when it has none Muster knows.
    public static func request(for provider: ProviderConfig, key: String) -> URLRequest? {
        guard !key.isEmpty else { return nil }
        let url: URL? = switch provider.brand {
        case "deepseek": URL(string: "https://api.deepseek.com/user/balance")
        case "openrouter": URL(string: "https://openrouter.ai/api/v1/key")
        case "kimi": provider.baseURL.host()?.hasSuffix("moonshot.cn") == true
            ? URL(string: "https://api.moonshot.cn/v1/users/me/balance")
            : URL(string: "https://api.moonshot.ai/v1/users/me/balance")
        default: nil
        }
        guard let url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    /// Reads the answer of `request(for:key:)`. Nil when it is not the shape that provider documents.
    /// `currency` is for providers whose answer does not name one (Kimi: yuan on moonshot.cn).
    public static func parse(_ data: Data, brand: String?, currency: String = "USD", at now: Date) -> ProviderBalance? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func number(_ value: Any?) -> Double? {
            if let double = value as? Double { return double }
            if let int = value as? Int { return Double(int) }
            if let string = value as? String { return Double(string) }
            return nil
        }
        switch brand {
        case "deepseek":
            // {"is_available": true, "balance_infos": [{"currency": "CNY", "total_balance": "110.00", …}]}
            guard let infos = object["balance_infos"] as? [[String: Any]], let first = infos.first,
                  let total = number(first["total_balance"]) else { return nil }
            return ProviderBalance(kind: .remaining(total, currency: first["currency"] as? String ?? "USD"), seenAt: now)
        case "openrouter":
            // {"data": {"usage": 4.2, "limit": 10, …}}
            guard let key = object["data"] as? [String: Any], let usage = number(key["usage"]) else { return nil }
            return ProviderBalance(kind: .spent(usage, limit: number(key["limit"])), seenAt: now)
        case "kimi":
            // {"code": 0, "data": {"available_balance": 49.58, …}}
            guard let body = object["data"] as? [String: Any], let available = number(body["available_balance"]) else { return nil }
            return ProviderBalance(kind: .remaining(available, currency: currency), seenAt: now)
        default:
            return nil
        }
    }
}
