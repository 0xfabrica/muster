import Foundation
@testable import MusterCore
import Testing

/// A teammate naming the person (ADR 0045).
@Suite("Mentions of the person")
struct PersonMentionTests {
    @Test func theFullNameOrTheFirstNameAsAWholeWord() {
        #expect(PersonMention.found(in: "@Ana Ruiz corregido lo que dije", name: "Ana Ruiz"))
        #expect(PersonMention.found(in: "ok @ana, done", name: "Ana Ruiz"))
        #expect(PersonMention.found(in: "listo @Ana", name: "Ana Ruiz"))
        #expect(!PersonMention.found(in: "@Anarchy is a word", name: "Ana Ruiz"))
        #expect(!PersonMention.found(in: "Ana Ruiz said so", name: "Ana Ruiz"))
        #expect(!PersonMention.found(in: "@CMO please", name: ""))
        #expect(PersonMention.names(for: "Ana Ruiz") == ["Ana Ruiz", "Ana"])
        // Accents and case do not matter; another @ before it does not hide it.
        #expect(PersonMention.found(in: "@Lucía y @jose, mirad esto", name: "José García"))
        #expect(PersonMention.found(in: "cc @Fleet @MARTA", name: "Marta Ruiz"))
        #expect(!PersonMention.found(in: "@Martas everywhere", name: "Marta Ruiz"))
        #expect(!PersonMention.found(in: "ends with @", name: "Marta"))
    }
}

@MainActor
@Suite("Mentions in the app", .serialized)
struct MentionModelTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    @Test func aReplyThatNamesThePersonIsReportedOnce() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([[.text("@Marta the villa is booked.")], [.text("Nothing else.")]])
        let model = AppModel.offline(
            store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
            secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider }
        )
        model.setUserName("Marta Ruiz")
        let heard = Locked<[(String, UUID?)]>([])
        model.onMentioned = { agent, room, text in heard.value.append((text, room)) }
        let agent = try #require(model.agents.first)

        model.send("book it", to: agent.id)
        await model.waitForReply(agent.id)
        model.send("anything else?", to: agent.id)
        await model.waitForReply(agent.id)

        #expect(heard.value.count == 1)
        #expect(heard.value.first?.0 == "@Marta the villa is booked.")
        #expect(heard.value.first?.1 == nil)
    }
}
