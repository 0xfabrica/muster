import Foundation
import MusterCore
import Testing

/// Telegram's Bot API in miniature: a bot called muster_test_bot, messages the test queues, and
/// everything the bot sends.
final class FakeTelegram: @unchecked Sendable {
    var queued: [[String: Any]] = []
    var sent: [(chat: Int64, text: String)] = []
    var nextID = 1

    func message(_ text: String, chat: Int64, type: String = "private") {
        queued.append(["update_id": nextID, "message": ["text": text, "chat": ["id": chat, "type": type]]])
        nextID += 1
    }

    func fetch(_ request: URLRequest) async throws -> Data {
        let method = request.url!.lastPathComponent
        let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
        let result: Any
        switch method {
        case "getMe": result = ["id": 1, "is_bot": true, "username": "muster_test_bot"]
        case "getUpdates":
            let offset = body["offset"] as? Int ?? 0
            result = queued.filter { ($0["update_id"] as? Int ?? 0) >= offset }
        case "sendMessage":
            sent.append(((body["chat_id"] as? NSNumber)!.int64Value, body["text"] as! String))
            result = ["message_id": sent.count]
        default: result = NSNull()
        }
        return try JSONSerialization.data(withJSONObject: ["ok": true, "result": result])
    }
}

@Suite("Telegram")
struct TelegramAPITests {
    @Test func aTokenIsCheckedBeforeAnythingGoesOut() {
        #expect(TelegramAPI.looksLikeToken("123456789:AAHdqTcvCH1vGWJxfSeofSAs0K5PALDsaw"))
        #expect(!TelegramAPI.looksLikeToken("sk-not-a-bot"))
        #expect(!TelegramAPI.looksLikeToken("123:short"))
    }
}

@MainActor
@Suite("Telegram in the harness", .serialized)
struct TelegramHarnessTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }
    let token = "123456789:AAHdqTcvCH1vGWJxfSeofSAs0K5PALDsaw"

    @Test func onlyThePairedChatIsAnswered() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let telegram = FakeTelegram()
        let provider = ScriptedProvider([[.text("Two check-ins today.")]])
        let secrets = MemorySecrets.keyed
        let model = AppModel.offline(
            store: store, secrets: secrets, makeProvider: { _, _ in provider },
            telegramFetch: { try await telegram.fetch($0) }
        )
        let agent = try #require(model.agents.first)
        try await model.connectTelegram(token: token, agentID: agent.id, listen: false)
        #expect(model.telegram?.botName == "muster_test_bot")
        #expect(secrets.values[TelegramLink.tokenKey] == token)
        let code = try #require(model.telegramPairingCode)

        // A stranger, a wrong code and a group are all ignored; the right code pairs.
        telegram.message("hello", chat: 666)
        telegram.message("/start 000000x", chat: 42)
        telegram.message("/start \(code)", chat: 7, type: "group")
        telegram.message("/start \(code)", chat: 42)
        try await model.pollTelegram(wait: 0)
        #expect(model.telegram?.chatID == 42)
        #expect(telegram.sent.map(\.chat) == [42])
        #expect(model.telegramPairingCode == nil)

        telegram.message("anything today?", chat: 42)
        telegram.message("let me in", chat: 666)
        try await model.pollTelegram(wait: 0)
        #expect(telegram.sent.last?.chat == 42)
        #expect(telegram.sent.last?.text == "Two check-ins today.")
        #expect(telegram.sent.count == 2)
        #expect(model.messages(for: agent.id).first?.content == "anything today?")

        model.disconnectTelegram()
        #expect(model.telegram == nil)
        #expect(secrets.values[TelegramLink.tokenKey] == nil)
    }

    @Test func anApprovalIsOnlyAnnouncedNeverGiven() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let telegram = FakeTelegram()
        let provider = ScriptedProvider([
            [call("run_command", #"{"command":"ls","reason":"to look"}"#)],
            [.text("Nothing there.")],
        ])
        let model = AppModel.offline(
            store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider },
            telegramFetch: { try await telegram.fetch($0) }
        )
        let agent = try #require(model.agents.first)
        try await model.connectTelegram(token: token, agentID: agent.id, listen: false)
        telegram.message("/start \(model.telegramPairingCode!)", chat: 42)
        try await model.pollTelegram(wait: 0)

        telegram.message("look around", chat: 42)
        telegram.message("yes", chat: 42)
        let round = Task { try await model.pollTelegram(wait: 0) }
        await eventually { telegram.sent.contains { $0.text.contains("needs your OK in Muster") } }
        let card = try #require(model.messages(for: agent.id).last { $0.activity != nil })
        #expect(card.activity?.status == .waiting)
        model.resolveApproval(card.id, approve: false)
        try await round.value
        // "yes" from the chat went to the teammate as a message; it approved nothing.
        #expect(model.messages(for: agent.id).first { $0.id == card.id }?.activity?.status == .denied)
    }
}
