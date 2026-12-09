import Foundation
import MusterCore
import Testing

@Suite("Google")
struct GoogleTests {
    @Test func signInAsksForThePersonsOwnClient() {
        let redirect = URL(string: "http://127.0.0.1:1455")!
        let page = GoogleOAuth.authorizationURL(
            clientID: "mine.apps.googleusercontent.com", redirect: redirect,
            scopes: GoogleApp.calendar.scopes, state: "state", verifier: "verifier"
        )
        let items = Dictionary(
            (URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { first, _ in first }
        )
        #expect(items["client_id"] == "mine.apps.googleusercontent.com")
        #expect(items["redirect_uri"] == redirect.absoluteString)
        #expect(items["access_type"] == "offline")
        #expect(items["code_challenge_method"] == "S256")
        #expect(items["client_secret"] == nil)
        #expect(items["scope"]?.contains("calendar.events") == true)
        let form = GoogleOAuth.codeForm(code: "c", clientID: "id", secret: "", redirect: redirect, verifier: "v")
        #expect(form["client_secret"] == nil)
        #expect(GoogleOAuth.codeForm(code: "c", clientID: "id", secret: "s", redirect: redirect, verifier: "v")["client_secret"] == "s")
    }

    @Test func eventsAndMailComeBackAsShortLines() {
        let events = Data(#"{"items":[{"summary":"Lunch","start":{"dateTime":"2026-11-04T13:00:00Z"}}]}"#.utf8)
        #expect(SystemGoogle.events(from: events) == "2026-11-04T13:00:00Z Lunch")
        let list = Data(#"{"messages":[{"id":"m1"}]}"#.utf8)
        #expect(SystemGoogle.messageIDs(from: list) == ["m1"])
        let message = Data(#"{"id":"m1","payload":{"headers":[{"name":"From","value":"Ada"},{"name":"Subject","value":"Hi"}]}}"#.utf8)
        #expect(SystemGoogle.messageLine(from: message) == "m1 — Ada — Hi")
        #expect(SystemGoogle.rfc822(to: "a@b.c", subject: "Hi", body: "There").contains("Subject:") == false)
    }

    @Test func aMissingClientIsRefused() async {
        let fetch: HTTPFetch = { request in
            (Data(), HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!)
        }
        await #expect(throws: GoogleError.self) {
            try await GoogleSignIn(fetch: fetch).run(
                clientID: "  ", secret: "", scopes: [], redirect: URL(string: "http://127.0.0.1:1")!,
                open: { _ in }, waitForCallback: { URL(string: "http://127.0.0.1:1")! }
            )
        }
    }
}

final class FakeGoogle: GoogleAPI, @unchecked Sendable {
    var mail: [String] = []
    var drafted: [(String, String, String)] = []
    var events = "Monday Lunch"
    var added: [String] = []

    func events(from: Date, to: Date) async throws -> String { events }
    func addEvent(title: String, start: Date, end: Date, allDay: Bool, location: String?) async throws -> String {
        added.append(title)
        return "Added “\(title)” to Google Calendar."
    }
    func searchMail(_ query: String) async throws -> String { mail.joined(separator: "\n") }
    func readMail(_ id: String) async throws -> String { "body" }
    func draftMail(to: String, subject: String, body: String) async throws -> String {
        drafted.append((to, subject, body))
        return "Saved a draft to \(to)."
    }
    func searchDrive(_ query: String) async throws -> String { "No files." }
    func readDrive(_ id: String) async throws -> String { id }
    func readDoc(_ id: String) async throws -> String { "Notes" }
    func readSheet(_ id: String, range: String) async throws -> String { "A" }
    func appendSheet(_ id: String, range: String, values: [[String]]) async throws -> String { "Added \(values.count) rows." }
}

@MainActor
@Suite("Google in the harness", .serialized)
struct GoogleHarnessTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test func gmailStaysOffUntilItIsOnAndADraftWaits() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let google = FakeGoogle()
        google.mail = ["m1 — Ada — Hi"]
        let provider = ScriptedProvider([
            [call("gmail_search", #"{"query":"newer_than:2d"}"#)],
            [.text("Nothing yet.")],
            [call("gmail_search", #"{"query":"newer_than:2d"}"#, id: "c2")],
            [.text("Two.")],
            [call("gmail_draft", #"{"to":"ada@example.com","subject":"Hi","body":"There"}"#, id: "c3")],
            [.text("Waiting.")],
        ])
        var saved = AppState.initial()
        saved.google = GoogleLink(
            clientID: "mine", email: "ada@example.com",
            scopes: GoogleApp.gmail.scopes, apps: []
        )
        try store.save(saved)
        let model = AppModel.offline(
            store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider }, google: google
        )
        let agent = try #require(model.agents.first)

        model.send("any mail?", to: agent.id)
        await model.waitForReply(agent.id)
        #expect(model.messages(for: agent.id).contains { $0.activity?.kind == .google } == false)

        #expect(model.setGoogle(.gmail, on: true, in: try #require(model.googleAccounts.first).id))
        model.send("any mail?", to: agent.id)
        await model.waitForReply(agent.id)
        let looked = try #require(model.messages(for: agent.id).last { $0.activity != nil })
        #expect(looked.activity?.status == .done)
        #expect(looked.activity?.arguments == nil)
        #expect(looked.activity?.output == "m1 — Ada — Hi")

        model.send("draft it", to: agent.id)
        await eventually { model.messages(for: agent.id).contains { $0.activity?.status == .waiting } }
        let card = try #require(model.messages(for: agent.id).last { $0.activity?.status == .waiting })
        #expect(google.drafted.isEmpty)
        model.resolveApproval(card.id, approve: false)
        await model.waitForReply(agent.id)
        #expect(google.drafted.isEmpty)
        #expect(model.messages(for: agent.id).first { $0.id == card.id }?.activity?.status == .denied)
    }
}

@MainActor
@Suite("More than one Google account")
struct GoogleAccountsTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test func aStateFromBeforeKeepsItsOneAccountAndItsTokens() throws {
        let old = #"{"clientID":"mine.apps.googleusercontent.com","email":"ada@example.com","scopes":["s"],"apps":["gmail"]}"#
        let link = try JSONDecoder().decode(GoogleLink.self, from: Data(old.utf8))
        #expect(link.clientID == "mine.apps.googleusercontent.com")
        #expect(link.accounts.count == 1)
        #expect(link.accounts.first?.email == "ada@example.com")
        #expect(link.accounts.first?.apps == [.gmail])
        // Its tokens stay where they were, so nobody signs in again.
        #expect(link.accounts.first?.tokenKey == GoogleLink.tokenKey)
        // Written back, it is the new shape and reads the same.
        let again = try JSONDecoder().decode(GoogleLink.self, from: JSONEncoder().encode(link))
        #expect(again == link)
        // A new account keeps its tokens apart.
        #expect(GoogleAccount().tokenKey != GoogleLink.tokenKey)
    }

    @Test func eachTeammateReadsOnlyTheAccountPickedForIt() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let mine = GoogleAccount(email: "ana@example.com", scopes: GoogleApp.gmail.scopes, apps: [.gmail])
        let dad = GoogleAccount(label: "Dad", email: "papa@example.com", scopes: GoogleApp.gmail.scopes, apps: [.gmail])
        var saved = AppState.demo()
        saved.google = GoogleLink(clientID: "mine", accounts: [mine, dad])
        try store.save(saved)
        let inboxes: [String: FakeGoogle] = [mine.email!: FakeGoogle(), dad.email!: FakeGoogle()]
        inboxes[mine.email!]?.mail = ["m1 — Lucía — Offsite"]
        inboxes[dad.email!]?.mail = ["p1 — Bank — Your statement"]
        let search = StreamEvent.toolCall(ToolCall(id: "g", name: "gmail_search", arguments: #"{"query":"newer_than:1d"}"#))
        // Lead runs on Anthropic and Rentals on xAI (AppState.demo), each with its own script.
        let brains = ["Anthropic": ScriptedProvider([[search], [.text("Done.")]]), "xAI": ScriptedProvider([[search], [.text("Done.")]])]
        let model = AppModel.offline(
            store: store, secrets: MemorySecrets.keyed,
            makeProvider: { config, _ in brains[config.name] ?? ScriptedProvider(text: "ok") },
            googleFor: { account in inboxes[account.email ?? ""]! }
        )
        let lead = try #require(model.agents.first)
        let helper = try #require(model.agents.first { $0.name == "Rentals" })
        model.setGoogleAccount(dad.id, for: helper.id)

        model.send("mail?", to: lead.id)
        await model.waitForReply(lead.id)
        model.send("mail?", to: helper.id)
        await model.waitForReply(helper.id)

        let leadCard = try #require(model.messages(for: lead.id).last { $0.activity?.kind == .google }?.activity)
        let helperCard = try #require(model.messages(for: helper.id).last { $0.activity?.kind == .google }?.activity)
        #expect(leadCard.output == "m1 — Lucía — Offsite")
        #expect(helperCard.output == "p1 — Bank — Your statement")
        // With two accounts, each card and each teammate's instructions say whose it is.
        #expect(helperCard.app == "Gmail · Dad")
        #expect(leadCard.app == "Gmail · ana@example.com")
        let told = brains["xAI"]?.received.first?.turns.first?.content ?? ""
        #expect(told.contains("the Google account Dad (papa@example.com)"))
    }

    @Test func removingAnAccountSendsItsTeammatesBackToTheFirst() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.demo())
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in ScriptedProvider(text: "ok") }
        let first = model.addGoogleAccount()
        let second = model.addGoogleAccount()
        let agent = try #require(model.agents.first)
        model.setGoogleAccount(second.id, for: agent.id)
        #expect(model.agent(agent.id)?.googleAccountID == second.id)
        // Picking the first is the same as picking none.
        model.setGoogleAccount(first.id, for: agent.id)
        #expect(model.agent(agent.id)?.googleAccountID == nil)
        model.setGoogleAccount(second.id, for: agent.id)

        model.removeGoogleAccount(second.id)

        #expect(model.googleAccounts.map(\.id) == [first.id])
        #expect(model.agent(agent.id)?.googleAccountID == nil)
        #expect(model.googleAccount(for: try #require(model.agent(agent.id)))?.id == first.id)
    }

    @Test func signingInAlwaysOffersTheAccountChooser() {
        let url = GoogleOAuth.authorizationURL(
            clientID: "mine", redirect: URL(string: "http://127.0.0.1:1")!, scopes: [], state: "s", verifier: "v"
        )
        #expect(url.absoluteString.contains("prompt=select_account%20consent"))
    }
}
