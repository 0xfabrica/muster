import Foundation
@testable import MusterCore
import Testing

@MainActor @Suite(.serialized) struct Review26Tests {
    @Test func aFailedReconnectClosesThePreviousSession() async throws {
        let w = try await WorkflowScene(ScriptedProvider([[call("read_file", #"{"path":"note.txt"}"#)], [.text("OK")]]))
        defer { w.cleanUp() }
        w.line.isDown = true
        await #expect(throws: RemoteError.self) { try await w.model.connectRemoteWorkspace(w.place) }
        guard case .lost = w.model.remoteStatus(of: w.place) else { Issue.record("Should be lost"); return }
        let dest = try #require(w.model.agent(w.id)?.destination)
        let blocked = w.model.whyNothingRuns(at: dest, for: w.id) != nil
        w.line.isDown = false
        w.model.send("read",to:w.id)
        await eventually { !w.model.isStreaming(w.id) || w.model.pendingApproval(of:w.id) != nil }
        if let card = w.model.pendingApproval(of:w.id) { w.model.resolveApproval(card.id,approve:true) }
        await w.model.waitForReply(w.id)
        #expect(blocked)
        #expect(!w.line.operations.contains("read"))
    }

    @Test func theCardIdentifiesTheSearchScope() async throws {
        let w = try await WorkflowScene(ScriptedProvider([
            [call("search_files", #"{"pattern":"hello","path":"docs","glob":"*.txt"}"#)], [.text("OK")]]))
        defer { w.cleanUp() }
        w.model.send("search", to: w.id)
        let card = try await w.answer(false)
        await w.model.waitForReply(w.id)
        let step = try #require(card.remote)
        let shown = step.subject + (step.preview ?? "")
        #expect(shown.contains("docs") && shown.contains("*.txt"))
    }

    @Test func aSecondTeammateDoesNotInheritTheFirstRead() async throws {
        let w = try await WorkflowScene(ScriptedProvider([
            [call("read_file", #"{"path":"note.txt"}"#)], [.text("OK")],
            [call("edit_file", #"{"path":"note.txt","old_text":"red","new_text":"blue"}"#)], [.text("OK")]]))
        defer { w.cleanUp() }
        try w.worker.write("note.txt","red")
        w.model.send("read",to:w.id)
        try await w.answer()
        await w.model.waitForReply(w.id)
        let other = w.scene.mate
        do { try w.model.setDestination(w.place,for:other) } catch { return }
        w.model.send("edit",to:other)
        await eventually { !w.model.isStreaming(other) || w.model.pendingApproval(of:other) != nil }
        let pending = w.model.pendingApproval(of:other)
        if let pending { w.model.resolveApproval(pending.id,approve:false) }
        await w.model.waitForReply(other)
        #expect(pending?.activity.remote?.preview?.contains("-red") != true)
        #expect(pending == nil)
    }

    @Test func anEmptyStatusReplyDoesNotConfirmACommand() async throws {
        let w = try await WorkflowScene(ScriptedProvider([
            [call("run_command", #"{"command":"echo demo"}"#)], [.text("OK")]]))
        defer { w.cleanUp() }
        let session = try #require(w.model.remoteSessions[w.place])
        w.line.fail(.afterSending)
        w.line.isDown = true
        w.model.send("go",to:w.id)
        try await w.answer()
        await w.model.waitForReply(w.id)
        let msg = try #require(w.model.messages(for:w.id).first { $0.activity?.remote?.canBeAsked == true })
        let root = w.worker.root
        let stub = FakeRemote { request in
            try FakeRemote.reply(to:request,["state":.string("done"), "answer":.object(["ok":.bool(true),"result":.object([:])])],changing:["root":.string(root)])
        }
        let connection = RemoteConnection(workspace:session.connection.workspace,transport:stub)
        w.model.remoteSessions[w.place] = RemoteSession(connection:connection,boot:session.boot,pause:{ _ in })
        await w.model.askAboutStep(msg.id,of:w.id)
        let status = w.model.message(msg.id,in:w.id)?.activity?.status
        #expect(status != .done)
    }

    @Test func aLiteralEndMarkerIsNotANewline() {
        let diff = UnifiedDiff.make(from:"one",to:"one⟨no line end⟩\n")
        #expect(!diff.isEmpty)
        let restore = try? RemoteSession.restoring("note.txt",to:"one⟨no line end⟩\n",from:"one")
        #expect(restore?.preview != "(an empty file)")
    }
}
