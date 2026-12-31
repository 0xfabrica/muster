import Foundation
@testable import MusterCore
import Testing

@Suite("Audit fixes")
struct AuditFixesTests {
    @Test func toolCallAssemblerSeparatesParallelCallsWithOmittedIndex() {
        var assembler = ToolCallAssembler()
        assembler.add(.init(index: 0, id: "call_a", name: "read_file", arguments: #"{"path":"a.swift"}"#))
        assembler.add(.init(index: 0, id: "call_b", name: "read_file", arguments: #"{"path":"b.swift"}"#))
        #expect(assembler.drain() == [
            ToolCall(id: "call_a", name: "read_file", arguments: #"{"path":"a.swift"}"#),
            ToolCall(id: "call_b", name: "read_file", arguments: #"{"path":"b.swift"}"#),
        ])
    }

    @Test func chatGPTRefreshKeepsIDTokenAndScopesWhenOmitted() async throws {
        let signIn = ChatGPTSignIn { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let body = Data(#"{"access_token":"fresh-access","expires_in":3600}"#.utf8)
            return (body, response)
        }
        let existing = ChatGPTSecrets(
            accessToken: "old-access",
            refreshToken: "old-refresh",
            idToken: "existing-id-token",
            expiresAt: .distantPast,
            scopes: [ChatGPTPlan.planScope]
        )
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let renewed = try await signIn.refresh(existing, clientID: "client-1", now: now)
        #expect(renewed.accessToken == "fresh-access")
        #expect(renewed.refreshToken == "old-refresh")
        #expect(renewed.idToken == "existing-id-token")
        #expect(renewed.scopes == [ChatGPTPlan.planScope])
        #expect(renewed.expiresAt == now.addingTimeInterval(3600))
    }

    @Test func vaultHostRejectsInsecureAndPseudoSchemes() {
        #expect(VaultLogin.host("https://bank.example.com/login") == "bank.example.com")
        #expect(VaultLogin.host("bank.example.com/login") == "bank.example.com")
        #expect(VaultLogin.host("http://bank.example.com/login") == nil)
        #expect(VaultLogin.host("javascript://bank.example.com/%0aalert(1)") == nil)
        #expect(VaultLogin.host("javascript:alert(1)") == nil)
        #expect(VaultLogin.host("file:///etc/passwd") == nil)
        #expect(VaultLogin.host("data:text/html,bank.example.com") == nil)
    }

    @Test func daytonaDeleteTreats404AsAlreadyDeletedAndPreservesBasePath() async throws {
        let seenURL = LockedBox<URL?>(nil)
        let client = DaytonaClient(apiKey: "daytona-key") { request in
            seenURL.set(request.url)
            let response = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
            return (Data(), response)
        }
        let computer = DaytonaComputer(
            sandboxID: "sb-123",
            agentID: UUID(),
            name: "Fleet computer",
            platform: .linux,
            status: "running",
            regionID: "earth",
            apiBaseURL: URL(string: "https://api.daytona.com/v2")!,
            toolboxURL: URL(string: "https://toolbox.daytona.com/sb-123")!,
            createdAt: .now
        )
        try await client.delete(computer)
        #expect(seenURL.get()?.absoluteString == "https://api.daytona.com/v2/sandboxes/sb-123")
    }

    @Test func googleAndMailStripHeaderNewlinesAndExtractEnvelopeAddress() {
        let encoded = SystemGoogle.rfc822(to: "a@example.com\r\nBcc: evil@example.com", subject: "Hi\r\nX-Injected: 1", body: "Body")
        var padded = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while padded.count % 4 != 0 { padded.append("=") }
        let decoded = String(decoding: Data(base64Encoded: padded) ?? Data(), as: UTF8.self)
        #expect(!decoded.contains("\r\nBcc:"))
        #expect(!decoded.contains("\r\nX-Injected:"))

        let account = MailAccount(address: "me@example.com", name: "Me\r\nInjected", host: "smtp.example.com", port: 465, security: .ssl)
        let eml = MailMessage.render(from: account, to: ["you@example.com\nBcc: x@y.com"], cc: [], subject: "Hello\r\nEvil: 1", body: "Text", date: .now, id: "1@example.com")
        #expect(!eml.contains("\r\nBcc:"))
        #expect(!eml.contains("\r\nEvil:"))
        #expect(SMTPSender.envelopeAddress("Marta Ruiz <marta@example.com>") == "marta@example.com")
        #expect(SMTPSender.envelopeAddress("plain@example.com") == "plain@example.com")
    }

    @Test func openCodeProtectsDashPrefixedPrompts() {
        let args = LocalBrain.openCode.arguments(model: "opencode/test-free", system: nil, prompt: "--version")
        #expect(!args.contains("--version"))
        #expect(args.contains(" --version"))
    }
}

@MainActor
@Suite("Audit harness fixes", .serialized)
struct AuditHarnessFixesTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test func diagnosticsReportRedactsProviderKeys() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let secrets = MemorySecrets.keyed
        let model = AppModel.offline(store: store, secrets: secrets)
        let openai = try #require(model.providers.first { $0.name == "OpenAI" })
        try model.setAPIKey("sk-super-secret-value-9999", for: openai.id)
        model.diagnostics.record(.provider, "Failed with sk-super-secret-value-9999 on request", at: .now)
        let report = model.diagnosticsReport(appVersion: "1.0")
        #expect(!report.contains("sk-super-secret-value-9999"))
        #expect(report.contains("[redacted]"))
    }

    @Test func deletingTeammateWhileWaitingForApprovalDeniesPendingCard() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("run_command", #"{"command":"echo hi"}"#)],
            [.text("Done.")],
        ])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider }).offeringEveryTool()
        let agent = model.addAgent()

        model.send("run echo", to: agent.id)
        await eventually { model.isWaitingForApproval(agent.id) }
        #expect(model.isWaitingForApproval(agent.id))

        model.deleteAgent(agent.id)
        #expect(!model.isWaitingForApproval(agent.id))
        #expect(model.agent(agent.id) == nil)
    }

#if os(macOS)
    @Test func roomFinishPreservesPictureOnlyUserMessage() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([[.text("Looks good.")]])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider })
        let first = try #require(model.agents.first)
        let second = model.addAgent()
        let room = model.addRoom(name: "Design", memberIDs: [first.id, second.id])

        let photo = try model.importPastedImage(PictureTests.png(width: 40, height: 20), for: first.id)
        model.post("", to: room.id, references: [photo])
        await model.waitForRoom(room.id)

        let messages = model.room(room.id)?.messages ?? []
        let mine = messages.filter { $0.role == .user }
        #expect(mine.contains { $0.attachments == [photo] })
    }
#endif
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func set(_ next: Value) { lock.withLock { value = next } }
    func get() -> Value { lock.withLock { value } }
}
