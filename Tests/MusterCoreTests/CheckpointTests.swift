import Foundation
@testable import MusterCore
import Testing

/// Checkpoints with a real temporary workspace (ADR 0041).
@Suite("Checkpoints")
struct CheckpointTests {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("checkpoints-\(UUID().uuidString)")
    let agentID = UUID()
    var space: Workspace { Workspace(root: base.appendingPathComponent("work")) }
    var store: CheckpointStore { CheckpointStore(root: base.appendingPathComponent("Checkpoints")) }

    @Test func anEditRecordsThePreviousBytesAndRestoresThem() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try space.write("plan.md", "villa at 2,600")
        let card = UUID()
        let kept = try store.record(before: "plan.md", in: space, agentID: agentID, messageID: card)
        try space.edit("plan.md", replacing: "2,600", with: "2,900")
        store.settle(kept.id, agentID: agentID, in: space)
        #expect(store.checkpoint(for: card, agentID: agentID)?.existed == true)

        let restored = try store.restore(kept.id, agentID: agentID, in: space, undoMessageID: UUID())
        #expect(try space.read("plan.md") == "villa at 2,600")
        #expect(!restored.changedSince)
    }

    @Test func restoringACreationRemovesTheFile() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try space.prepare()
        let kept = try store.record(before: "notes/new.md", in: space, agentID: agentID, messageID: UUID())
        try space.write("notes/new.md", "draft")
        store.settle(kept.id, agentID: agentID, in: space)
        // Changed after the step: the restore still wins, and says so.
        try space.write("notes/new.md", "draft, edited by hand")
        let restored = try store.restore(kept.id, agentID: agentID, in: space, undoMessageID: UUID())
        #expect(restored.changedSince)
        #expect(!FileManager.default.fileExists(atPath: space.root.appendingPathComponent("notes/new.md").path))
    }

    @Test func restoreRefusesAPathOutsideTheWorkspace() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try space.prepare()
        #expect(throws: WorkspaceError.self) {
            try store.record(before: "../escape.md", in: space, agentID: agentID, messageID: UUID())
        }
        // A step kept in one folder is not put back into another.
        try space.write("a.md", "one")
        let kept = try store.record(before: "a.md", in: space, agentID: agentID, messageID: UUID())
        let elsewhere = Workspace(root: base.appendingPathComponent("other"))
        try elsewhere.prepare()
        #expect(throws: CheckpointError.movedOn("a.md")) {
            _ = try store.restore(kept.id, agentID: agentID, in: elsewhere, undoMessageID: UUID())
        }
    }

    @Test func restoreIsItselfUndoable() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try space.write("a.md", "before")
        let kept = try store.record(before: "a.md", in: space, agentID: agentID, messageID: UUID())
        try space.write("a.md", "after")
        store.settle(kept.id, agentID: agentID, in: space)
        let line = UUID()
        let restored = try store.restore(kept.id, agentID: agentID, in: space, undoMessageID: line)
        #expect(try space.read("a.md") == "before")
        #expect(store.checkpoint(for: line, agentID: agentID)?.id == restored.undo.id)
        _ = try store.restore(restored.undo.id, agentID: agentID, in: space, undoMessageID: UUID())
        #expect(try space.read("a.md") == "after")
    }

    @Test func pruneStopsOfferingOldSnapshots() throws {
        defer { try? FileManager.default.removeItem(at: base) }
        try space.write("a.md", "x")
        let first = UUID()
        try store.record(before: "a.md", in: space, agentID: agentID, messageID: first)
        for _ in 0..<CheckpointStore.perTeammate {
            try store.record(before: "a.md", in: space, agentID: agentID, messageID: UUID())
        }
        #expect(store.checkpoint(for: first, agentID: agentID) == nil)
        #expect(store.load(agentID).count == CheckpointStore.perTeammate)
        #expect(store.messageIDs()[agentID]?.contains(first) == false)
    }
}

/// Restore from the chat: the card, the line, and what the teammate hears.
@MainActor
@Suite("Checkpoints in the harness", .serialized)
struct HarnessCheckpointTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    @Test func theCardOffersRestoreAndTheLineUndoesIt() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("edit_file", #"{"path":"plan.md","old_text":"2,600","new_text":"2,900"}"#)],
            [.text("Updated the price.")],
            [.text("Noted.")],
        ])
        let model = AppModel.offline(
            store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
            secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider }
        )
        let agent = try #require(model.agents.first)
        let space = model.workspace(for: agent.id)
        try space.write("plan.md", "villa at 2,600")
        model.send("raise the price", to: agent.id)
        await model.waitForReply(agent.id)

        let card = try #require(model.messages(for: agent.id).first { $0.activity?.kind == .edit })
        #expect(card.activity?.checkpointed == true)
        #expect(model.restorable[agent.id]?.contains(card.id) == true)

        model.restore(card.id, of: agent.id)
        #expect(try space.read("plan.md") == "villa at 2,600")
        let line = try #require(model.messages(for: agent.id).last)
        #expect(line.activity?.restoredFrom == card.id)
        #expect(model.restorable[agent.id]?.contains(line.id) == true)

        // The teammate is told, in words, at its next answer.
        model.send("what changed?", to: agent.id)
        await model.waitForReply(agent.id)
        #expect(provider.received.last?.turns.contains { $0.content == "[The person put plan.md back as it was before an earlier step of mine]" } == true)

        model.restore(line.id, of: agent.id)
        #expect(try space.read("plan.md") == "villa at 2,900")
    }
}
