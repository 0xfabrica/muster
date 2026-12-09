import Foundation
import MusterCore
import Testing

@Suite("Mail from the person's own account")
struct MailMessageTests {
    let account = MailAccount(address: "contacto@example.com", name: "Marta Núñez", host: "smtp.example.com", port: 465, security: .ssl)

    @Test func thePortSettlesTheSecurity() {
        var account = MailAccount(address: "a@b.es", name: "", host: "smtp.ionos.es", port: 587, security: .ssl)
        #expect(account.effectiveSecurity == .startTLS)
        account.port = 465
        account.security = .startTLS
        #expect(account.effectiveSecurity == .ssl)
        account.port = 2525
        #expect(account.effectiveSecurity == .startTLS)
        #expect(MailServerPreset.ionos.port == 587)
    }

    @Test func aMessageIsStandardAndKeepsAccents() throws {
        let text = MailMessage.render(
            from: account, to: ["vicky@acme.co"], cc: ["sam@acme.co"],
            subject: "Reunión del jueves", body: "Hola Vicky,\nnos vemos el jueves.",
            date: Date(timeIntervalSince1970: 1_800_000_000), id: "abc@example.com"
        )
        #expect(text.contains("From: =?UTF-8?B?"))
        #expect(text.contains("<contacto@example.com>\r\n"))
        #expect(text.contains("To: vicky@acme.co\r\n"))
        #expect(text.contains("Cc: sam@acme.co\r\n"))
        #expect(text.contains("Subject: =?UTF-8?B?\(Data("Reunión del jueves".utf8).base64EncodedString())?=\r\n"))
        #expect(text.contains("Message-ID: <abc@example.com>\r\n"))
        #expect(text.contains("Content-Type: text/plain; charset=UTF-8\r\n"))
        #expect(text.contains("Content-Transfer-Encoding: base64\r\n"))
        // Every line ends in CRLF, and none is longer than the standard allows.
        #expect(!text.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
        #expect(text.components(separatedBy: "\r\n").allSatisfy { $0.count <= 998 })
        let encoded = try #require(text.components(separatedBy: "\r\n\r\n").last)
        let body = try #require(Data(base64Encoded: encoded.replacingOccurrences(of: "\r\n", with: "")))
        #expect(String(decoding: body, as: UTF8.self) == "Hola Vicky,\r\nnos vemos el jueves.")
    }

    @Test func plainSubjectsStayPlain() {
        let text = MailMessage.render(from: account, to: ["a@b.co"], cc: [], subject: "Thursday", body: "Hi",
                                      date: .now, id: "x@y")
        #expect(text.contains("Subject: Thursday\r\n"))
        #expect(!text.contains("Cc:"))
    }

    @Test func knownServersFillThemselvesIn() {
        let google = MailServerPreset.allCases.first { $0.title.contains("Google") }
        #expect(google?.host == "smtp.gmail.com" && google?.port == 465 && google?.security == .ssl)
        #expect(MailServerPreset.guess(for: "me@outlook.com") == .microsoft)
        #expect(MailServerPreset.guess(for: "me@icloud.com") == .icloud)
    }
}

@MainActor
@Suite("Sending a draft", .serialized)
struct DraftSendingTests {
    final class Outbox: @unchecked Sendable {
        var sent: [(account: MailAccount, password: String, recipients: [String], message: String)] = []
    }

    @Test func sendingADraftUsesTheAccountAndMarksItSent() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let outbox = Outbox()
        let provider = ScriptedProvider([
            [call("draft_email", #"{"to":["vicky@acme.co"],"cc":["sam@acme.co"],"subject":"Hi","body":"Thursday works."}"#)],
            [.text("Draft above.")],
        ])
        let model = AppModel.offline(
            store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            sendMail: { account, password, recipients, message in
                outbox.sent.append((account, password, recipients, message))
            }
        )
        let account = try model.saveMailAccount(
            MailAccount(address: "contacto@example.com", name: "Example", host: "smtp.example.com", port: 465, security: .ssl),
            password: "app-password"
        )
        let agent = try #require(model.agents.first)
        model.send("write to Vicky", to: agent.id)
        await model.waitForReply(agent.id)
        let id = try #require(model.messages(for: agent.id).first { $0.draft != nil }?.id)

        #expect(await model.sendDraft(id, of: agent.id, from: account.id) == nil)
        #expect(outbox.sent.count == 1)
        #expect(outbox.sent[0].password == "app-password")
        #expect(outbox.sent[0].recipients == ["vicky@acme.co", "sam@acme.co"])
        let draft = try #require(model.messages(for: agent.id).first { $0.id == id }?.draft)
        #expect(draft.status == .sent)
        #expect(draft.sentFrom == "contacto@example.com")
    }

    @Test func aDraftWithNoRecipientIsNotSent() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let outbox = Outbox()
        let provider = ScriptedProvider([
            [call("draft_email", #"{"subject":"Hi","body":"x"}"#)],
            [.text("Draft above.")],
        ])
        let model = AppModel.offline(
            store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            sendMail: { account, password, recipients, message in outbox.sent.append((account, password, recipients, message)) }
        )
        let account = try model.saveMailAccount(MailAccount(address: "a@b.co", name: "", host: "h", port: 587, security: .startTLS), password: "p")
        let agent = try #require(model.agents.first)
        model.send("write something", to: agent.id)
        await model.waitForReply(agent.id)
        let id = try #require(model.messages(for: agent.id).first { $0.draft != nil }?.id)
        #expect(await model.sendDraft(id, of: agent.id, from: account.id) != nil)
        #expect(outbox.sent.isEmpty)
    }
}
