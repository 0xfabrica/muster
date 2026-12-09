import Foundation
import MusterCore
import Testing

@Suite("Vault")
struct VaultTests {
    @Test func aSiteIsABareHost() {
        #expect(VaultLogin.host("https://www.Bank.example.com/login?next=/") == "bank.example.com")
        #expect(VaultLogin.host("villaolivar.es/book") == "villaolivar.es")
        #expect(VaultLogin.host("not a site") == nil)
        #expect(VaultLogin.host("localhost") == nil)
    }

    @Test func onlyTheAddressFieldNamesThePage() {
        let honest = "window “Sign in”\n  textfield “Address and Search” = https://bank.example.com/login [e3]\n  textfield “Email” [e4]"
        #expect(VaultLogin.pageHost(in: honest) == "bank.example.com")
        // A page that names the bank in its text, on another site, is not the bank.
        let lure = "window “bank.example.com”\n  text “bank.example.com”\n  textfield “Address and Search” = evil.test/?to=bank.example.com [e3]"
        #expect(VaultLogin.pageHost(in: lure) == "evil.test")
        #expect(VaultLogin.pageHost(in: "window “Notes”\n  textfield “Title” = bank.example.com [e1]") == nil)
    }

    @Test func aLoginBelongsToItsSiteAndItsSubdomains() {
        let login = VaultLogin(site: "example.com", username: "m")
        #expect(login.belongs(to: "example.com"))
        #expect(login.belongs(to: "login.example.com"))
        #expect(!login.belongs(to: "notexample.com"))
        #expect(!login.belongs(to: "example.com.evil.test"))
    }
}

/// A browser on a sign-in page, at whichever site the test says.
final class SignInDesktop: DesktopReader, @unchecked Sendable {
    let address: String
    var actions: [DesktopAction] = []
    init(address: String) { self.address = address }

    func toolURL() -> URL? { URL(fileURLWithPath: "/usr/local/bin/agent-desktop") }
    func isTrusted() -> Bool { true }
    func openApps() async throws -> [String] { ["Safari"] }
    func look(at app: String) async throws -> DesktopWindow {
        DesktopWindow(
            app: app, snapshotID: "s1",
            outline: "window “Sign in”\n  textfield “Address and Search” = \(address) [e3]\n  textfield “Email” [e4]\n  securetextfield “Password” [e5]",
            controls: ["e3": "textfield “Address and Search”", "e4": "textfield “Email”", "e5": "securetextfield “Password”"]
        )
    }
    func act(_ action: DesktopAction) async throws -> String {
        actions.append(action)
        return "Done."
    }
}

@MainActor
@Suite("Vault in the harness", .serialized)
struct VaultHarnessTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    func harness(_ provider: ScriptedProvider, desktop: SignInDesktop, secrets: MemorySecrets) -> AppModel {
        let model = AppModel.offline(store: store, secrets: secrets, makeProvider: { _, _ in provider }, desktop: desktop).offeringEveryTool()
        model.setComputerUse(true)
        return model
    }

    @Test func thePasswordGoesToTheKeychainAndNeverToTheModel() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = MemorySecrets.keyed
        let desktop = SignInDesktop(address: "https://bank.example.com/login")
        let provider = ScriptedProvider([
            [call("ask_for_login", #"{"site":"bank.example.com","reason":"to read your balance"}"#)],
            [call("look_at_app", #"{"app":"Safari"}"#)],
            [call("fill_login", #"{"app":"Safari","site":"bank.example.com","username_ref":"e4","password_ref":"e5"}"#)],
            [.text("Signed in.")],
        ])
        let model = harness(provider, desktop: desktop, secrets: secrets)
        let agent = try #require(model.agents.first)

        model.send("what's my balance?", to: agent.id)
        await eventually { model.isWaitingForApproval(agent.id) }
        let request = try #require(model.messages(for: agent.id).last { $0.activity?.kind == .loginRequest })
        try model.answerLoginRequest(request.id, site: "bank.example.com", username: "marta@ruiz.es", password: "hunter2-secret")

        await eventually { model.messages(for: agent.id).contains { $0.activity?.kind == .lookAt } }
        await eventually { model.isWaitingForApproval(agent.id) }
        let look = try #require(model.messages(for: agent.id).last { $0.activity?.kind == .lookAt })
        model.resolveApproval(look.id, approve: true)
        await eventually { model.messages(for: agent.id).contains { $0.activity?.kind == .fillLogin } }
        let fill = try #require(model.messages(for: agent.id).last { $0.activity?.kind == .fillLogin })
        #expect(fill.activity?.arguments == "marta@ruiz.es → textfield “Email”\n•••••••• → securetextfield “Password”")
        model.resolveApproval(fill.id, approve: true)
        await model.waitForReply(agent.id)

        let login = try #require(model.logins.first)
        #expect(secrets.values[login.secretKey] == "hunter2-secret")
        #expect(desktop.actions == [
            .type(ref: "@s1:e4", text: "marta@ruiz.es"),
            .type(ref: "@s1:e5", text: "hunter2-secret"),
        ])
        let everything = provider.received.flatMap(\.turns).compactMap(\.content).joined()
            + model.messages(for: agent.id).map { "\($0.content) \($0.activity?.output ?? "") \($0.activity?.arguments ?? "")" }.joined()
        #expect(!everything.contains("hunter2"))
        model.flushSave()
        let saved = try String(contentsOf: directory.appendingPathComponent("state.json"), encoding: .utf8)
        #expect(!saved.contains("hunter2"))

        model.deleteLogin(login.id)
        #expect(model.logins.isEmpty)
        #expect(secrets.values[login.secretKey] == nil)
    }

    @Test func aLoginIsNotFilledOnAnotherSite() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = MemorySecrets.keyed
        let desktop = SignInDesktop(address: "bank-example.test/login?to=bank.example.com")
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Safari"}"#)],
            [call("fill_login", #"{"app":"Safari","site":"bank.example.com","username_ref":"e4","password_ref":"e5"}"#)],
            [.text("That is not the bank.")],
        ])
        let model = harness(provider, desktop: desktop, secrets: secrets)
        try model.saveLogin(site: "bank.example.com", username: "marta", password: "pw")
        let agent = try #require(model.agents.first)

        model.send("sign me in", to: agent.id)
        await eventually { model.isWaitingForApproval(agent.id) }
        let look = try #require(model.messages(for: agent.id).last { $0.activity != nil })
        model.resolveApproval(look.id, approve: true)
        await model.waitForReply(agent.id)

        #expect(desktop.actions.isEmpty)
        #expect(!model.messages(for: agent.id).contains { $0.activity?.kind == .fillLogin })
        #expect(provider.received[2].turns.last?.content?.contains("only filled on its own site") == true)
    }
}

@Suite("Vault cards")
struct VaultCardTests {
    @Test func aTypoIsCaughtBeforeSaving() {
        #expect(VaultCard.isNumber("4242 4242 4242 4242"))
        #expect(!VaultCard.isNumber("4242 4242 4242 4241"))
        #expect(!VaultCard.isNumber("1234"))
        #expect(VaultCard.expiry("4/27") == "04/27")
        #expect(VaultCard.expiry("04/2027") == "04/27")
        #expect(VaultCard.expiry("0427") == "04/27")
        #expect(VaultCard.expiry("13/27") == nil)
    }
}

@MainActor
@Suite("Vault cards in the harness", .serialized)
struct VaultCardHarnessTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    func harness(_ provider: ScriptedProvider, desktop: SignInDesktop, secrets: MemorySecrets) -> AppModel {
        let model = AppModel.offline(store: store, secrets: secrets, makeProvider: { _, _ in provider }, desktop: desktop).offeringEveryTool()
        model.setComputerUse(true)
        return model
    }

    @Test func aCardIsFilledOnItsSiteAndNeverReachesTheModel() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = MemorySecrets.keyed
        let desktop = SignInDesktop(address: "https://checkout.shop.example.com/pay")
        let provider = ScriptedProvider([
            [call("list_cards", "{}")],
            [call("look_at_app", #"{"app":"Safari"}"#)],
            [call("fill_card", #"{"app":"Safari","card":"4242","number_ref":"e4","code_ref":"e5"}"#)],
            [.text("Filled; say the word and I'll press pay.")],
        ])
        let model = harness(provider, desktop: desktop, secrets: secrets)
        try model.saveCard(name: "Work Visa", number: "4242 4242 4242 4242", expiry: "4/27", code: "321", sites: ["shop.example.com"])
        let agent = try #require(model.agents.first)

        model.send("pay the order", to: agent.id)
        await eventually { model.isWaitingForApproval(agent.id) }
        let look = try #require(model.messages(for: agent.id).last { $0.activity?.kind == .lookAt })
        model.resolveApproval(look.id, approve: true)
        await eventually { model.messages(for: agent.id).contains { $0.activity?.kind == .fillCard } }
        let fill = try #require(model.messages(for: agent.id).last { $0.activity?.kind == .fillCard })
        #expect(fill.activity?.arguments == "•••• 4242 → textfield “Email”\n••• → securetextfield “Password”")
        model.resolveApproval(fill.id, approve: true)
        await model.waitForReply(agent.id)

        #expect(desktop.actions == [.type(ref: "@s1:e4", text: "4242424242424242"), .type(ref: "@s1:e5", text: "321")])
        let everything = provider.received.flatMap(\.turns).compactMap(\.content).joined()
        #expect(everything.contains("Work Visa, ending 4242"))
        #expect(!everything.contains("4242424242424242"))
        #expect(!everything.contains("321"))
        model.flushSave()
        let saved = try String(contentsOf: directory.appendingPathComponent("state.json"), encoding: .utf8)
        #expect(!saved.contains("4242424242424242"))
    }

    @Test func aCardIsNotFilledOnAnotherSite() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let desktop = SignInDesktop(address: "https://shop-example.test/pay")
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Safari"}"#)],
            [call("fill_card", #"{"app":"Safari","card":"Work Visa","number_ref":"e4"}"#)],
            [.text("Not that site.")],
        ])
        let model = harness(provider, desktop: desktop, secrets: MemorySecrets.keyed)
        try model.saveCard(name: "Work Visa", number: "4242424242424242", expiry: "04/27", code: "321", sites: ["shop.example.com"])
        let agent = try #require(model.agents.first)

        model.send("pay", to: agent.id)
        await eventually { model.isWaitingForApproval(agent.id) }
        let look = try #require(model.messages(for: agent.id).last { $0.activity != nil })
        model.resolveApproval(look.id, approve: true)
        await model.waitForReply(agent.id)
        #expect(desktop.actions.isEmpty)
        #expect(provider.received[2].turns.last?.content?.contains("may only be used on shop.example.com") == true)
    }
}

@MainActor
@Suite("Vault addresses", .serialized)
struct VaultAddressTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test func anAddressIsFilledAfterRunAndItsLinesNeverReachTheModel() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = MemorySecrets.keyed
        let desktop = SignInDesktop(address: "https://book.example.com/guests")
        let provider = ScriptedProvider([
            [call("list_addresses", "{}")],
            [call("look_at_app", #"{"app":"Safari"}"#)],
            [call("fill_address", #"{"app":"Safari","address":"home","street_ref":"e4","city_ref":"e5"}"#)],
            [.text("Filled; say the word and I'll send it.")],
        ])
        let model = AppModel.offline(store: store, secrets: secrets, makeProvider: { _, _ in provider }, desktop: desktop).offeringEveryTool()
        model.setComputerUse(true)
        try model.saveAddress(label: "Home", lines: VaultAddress.Lines(street: "Calle Larios 7", city: "Málaga", country: "Spain"))
        let agent = try #require(model.agents.first)

        model.send("book the room with my home address", to: agent.id)
        await eventually { model.isWaitingForApproval(agent.id) }
        let look = try #require(model.messages(for: agent.id).last { $0.activity?.kind == .lookAt })
        model.resolveApproval(look.id, approve: true)
        await eventually { model.messages(for: agent.id).contains { $0.activity?.kind == .fillAddress } }
        let fill = try #require(model.messages(for: agent.id).last { $0.activity?.kind == .fillAddress })
        #expect(fill.activity?.arguments == "Street → textfield “Email”\nCity → securetextfield “Password”")
        model.resolveApproval(fill.id, approve: true)
        await model.waitForReply(agent.id)

        #expect(desktop.actions == [.type(ref: "@s1:e4", text: "Calle Larios 7"), .type(ref: "@s1:e5", text: "Málaga")])
        let everything = provider.received.flatMap(\.turns).compactMap(\.content).joined()
        #expect(everything.contains("Home, in Málaga"))
        #expect(!everything.contains("Calle Larios"))
        model.flushSave()
        let saved = try String(contentsOf: directory.appendingPathComponent("state.json"), encoding: .utf8)
        #expect(!saved.contains("Calle Larios"))
    }

    @Test func anAddressNeedsAStreetAndATown() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed).offeringEveryTool()
        #expect(throws: DesktopError.self) { try model.saveAddress(label: "Work", lines: VaultAddress.Lines(city: "Madrid")) }
        #expect(model.addresses.isEmpty)
    }
}
