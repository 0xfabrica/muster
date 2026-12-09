import Foundation
@testable import MusterCore
import Testing

/// Balances and plan limits, each from the provider's own documented answer (ADR 0043).
@Suite("Plans and balances")
struct QuotaTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func preset(_ name: String) throws -> ProviderConfig {
        try #require(ProviderConfig.presets().first { $0.name == name })
    }

    @Test func eachProviderIsAskedAtItsDocumentedAddress() throws {
        #expect(BalanceCheck.request(for: try preset("DeepSeek"), key: "k")?.url?.absoluteString == "https://api.deepseek.com/user/balance")
        #expect(BalanceCheck.request(for: try preset("OpenRouter"), key: "k")?.url?.absoluteString == "https://openrouter.ai/api/v1/key")
        #expect(BalanceCheck.request(for: try preset("Kimi"), key: "k")?.url?.absoluteString == "https://api.moonshot.ai/v1/users/me/balance")
        #expect(BalanceCheck.request(for: try preset("DeepSeek"), key: "k")?.value(forHTTPHeaderField: "Authorization") == "Bearer k")
        // No published balance, no request; no key, no request.
        #expect(BalanceCheck.request(for: try preset("Anthropic"), key: "k") == nil)
        #expect(BalanceCheck.request(for: try preset("DeepSeek"), key: "") == nil)
    }

    @Test func balancesAreReadInEachProvidersShape() {
        let deepSeek = Data(#"{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"110.00","granted_balance":"10.00","topped_up_balance":"100.00"}]}"#.utf8)
        #expect(BalanceCheck.parse(deepSeek, brand: "deepseek", at: now)?.kind == .remaining(110, currency: "CNY"))
        let openRouter = Data(#"{"data":{"label":"sk-or…","usage":4.2,"limit":10}}"#.utf8)
        #expect(BalanceCheck.parse(openRouter, brand: "openrouter", at: now)?.kind == .spent(4.2, limit: 10))
        let unlimited = Data(#"{"data":{"usage":1.5,"limit":null}}"#.utf8)
        #expect(BalanceCheck.parse(unlimited, brand: "openrouter", at: now)?.kind == .spent(1.5, limit: nil))
        let kimi = Data(#"{"code":0,"data":{"available_balance":49.58,"voucher_balance":46.58,"cash_balance":3.0},"status":true}"#.utf8)
        #expect(BalanceCheck.parse(kimi, brand: "kimi", at: now)?.kind == .remaining(49.58, currency: "USD"))
        #expect(BalanceCheck.parse(Data("nope".utf8), brand: "deepseek", at: now) == nil)
    }

    @Test func aBalanceReadsAsMoney() {
        let left = ProviderBalance(kind: .remaining(110, currency: "USD"), seenAt: now)
        // In the person's own number format: "$110.00" or "110,00 US$".
        #expect(left.line.hasSuffix(" left") && left.line.contains("110"))
        let spent = ProviderBalance(kind: .spent(4.2, limit: 10), seenAt: now)
        #expect(spent.line.contains("4") && spent.line.contains(" of ") && spent.line.hasSuffix(" used"))
    }

    @Test func thePlansLimitsComeFromItsHeaders() throws {
        let url = try #require(URL(string: "https://chatgpt.com/backend-api/codex/responses"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [
            "x-codex-primary-used-percent": "62.5",
            "x-codex-primary-reset-at": "1800003600",
            "x-codex-secondary-used-percent": "30",
        ]))
        let usage = try #require(ChatGPTPlan.planUsage(from: response))
        #expect(usage.used == 0.625)
        #expect(usage.resetsAt == Date(timeIntervalSince1970: 1_800_003_600))
        #expect(usage.weekly == 0.3)
        let plain = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [:]))
        #expect(ChatGPTPlan.planUsage(from: plain) == nil)
    }
}

@MainActor
@Suite("Plans and balances in the app", .serialized)
struct QuotaModelTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    @Test func aRefreshAsksOnlyProvidersThatPublishABalance() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let asked = Locked<[String]>([])
        let model = AppModel.offline(
            store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
            secrets: MemorySecrets.keyed,
            oauthFetch: { request in
                asked.value.append(request.url?.host() ?? "")
                let body = request.url?.host() == "api.deepseek.com"
                    ? #"{"balance_infos":[{"currency":"USD","total_balance":"12.50"}]}"#
                    : #"{"error":"no"}"#
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        )
        await model.waitForKeys()
        await model.refreshBalances()
        let deepSeek = try #require(model.providers.first { $0.brand == "deepseek" })
        #expect(model.balances[deepSeek.id]?.kind == .remaining(12.5, currency: "USD"))
        #expect(!asked.value.contains("api.anthropic.com"))
        #expect(model.balances.count == 1)
    }
}
