import Foundation
import MusterCore
import Testing

/// A Socket Mode connection that delivers the frames a test lines up, then closes.
final class FakeSocket: ChatSocket, @unchecked Sendable {
    var frames: [String]
    var sent: [String] = []
    init(_ frames: [String]) { self.frames = frames }

    func connect(to url: URL) async throws {}
    func receive() async throws -> String {
        guard !frames.isEmpty else { throw URLError(.networkConnectionLost) }
        return frames.removeFirst()
    }
    func send(_ text: String) async throws { sent.append(text) }
    func close() {}
}

/// Slack's Web API in miniature, recording what the bot posts.
final class FakeSlack: @unchecked Sendable {
    var posted: [(channel: String, text: String)] = []

    func fetch(_ request: URLRequest) async throws -> Data {
        let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
        let reply: [String: Any] = switch request.url!.lastPathComponent {
        case "auth.test": ["ok": true, "team": "Olivar"]
        case "apps.connections.open": ["ok": true, "url": "wss://example.invalid/link"]
        case "chat.postMessage":
            { posted.append((body["channel"] as! String, body["text"] as! String)); return ["ok": true] }()
        default: ["ok": false, "error": "unknown_method"]
        }
        return try JSONSerialization.data(withJSONObject: reply)
    }
}

func direct(_ text: String, user: String, id: String, channel: String = "D1", bot: Bool = false) -> String {
    var event: [String: Any] = ["type": "message", "channel_type": "im", "user": user, "channel": channel, "text": text]
    if bot { event["bot_id"] = "B1" }
    let data = try! JSONSerialization.data(withJSONObject: ["type": "events_api", "envelope_id": id, "payload": ["event": event]])
    return String(decoding: data, as: UTF8.self)
}

@Suite("Slack")
struct SlackEnvelopeTests {
    @Test func onlyAPersonsDirectMessageIsRead() {
        #expect(SlackAPI.envelope(direct("hi", user: "U1", id: "e1")) == .direct(envelopeID: "e1", user: "U1", channel: "D1", text: "hi"))
        #expect(SlackAPI.envelope(direct("echo", user: "U1", id: "e2", bot: true)) == .other(envelopeID: "e2"))
        #expect(SlackAPI.envelope(#"{"type":"disconnect"}"#) == .reconnect)
        #expect(SlackAPI.envelope(#"{"type":"hello"}"#) == .ignore)
        #expect(SlackAPI.acknowledgement("e1") == #"{"envelope_id":"e1"}"#)
    }
}

@MainActor
@Suite("Slack in the harness", .serialized)
struct SlackHarnessTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test func thePairedPersonIsAnsweredAndEveryEnvelopeAcknowledged() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let slack = FakeSlack()
        let socket = FakeSocket([])
        let provider = ScriptedProvider([[.text("Two check-ins today.")]])
        let secrets = MemorySecrets.keyed
        let model = AppModel.offline(
            store: store, secrets: secrets, makeProvider: { _, _ in provider },
            slackFetch: { try await slack.fetch($0) }, makeSocket: { socket }
        )
        let agent = try #require(model.agents.first)
        let app = "xapp-test-not-a-real-token"
        let bot = "xoxb-test-not-a-real-token"
        try await model.connectSlack(appToken: app, botToken: bot, agentID: agent.id, listen: false)
        #expect(model.slack?.team == "Olivar")
        #expect(secrets.values[SlackLink.botTokenKey] == bot)
        let code = try #require(model.slackPairingCode)

        socket.frames = [
            #"{"type":"hello"}"#,
            direct("hello", user: "U9", id: "e1"),
            direct("pair 000000", user: "U9", id: "e2"),
            direct("pair \(code)", user: "U1", id: "e3"),
            direct("anything today?", user: "U1", id: "e4"),
            direct("me too", user: "U9", id: "e5"),
            direct("Two check-ins today.", user: "U1", id: "e6", bot: true),
        ]
        await #expect(throws: (any Error).self) { try await model.listenToSlack() }
        await model.waitForSlack()

        #expect(socket.sent.count == 6)
        #expect(model.slack?.userID == "U1")
        #expect(slack.posted.count == 2)
        #expect(slack.posted.last?.text == "Two check-ins today.")
        #expect(model.messages(for: agent.id).filter { $0.role == .user }.map(\.content) == ["anything today?"])

        model.disconnectSlack()
        #expect(secrets.values[SlackLink.appTokenKey] == nil)
    }
}
