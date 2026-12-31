import Foundation
@testable import MusterCore
import Testing

/// Gemini plan with Muster's tools (ADR 0070). The CLI is a script that really calls the private
/// MCP server over the loopback, so the process, the plugin files and the held call are all real.
@Suite("Gemini plan tools", .serialized)
struct GeminiToolTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }
    var runs: URL { directory.appendingPathComponent("runs") }
    let readFile = ToolSpec(name: "read_file", description: "Read a file.", parameters: .object(["type": .string("object")]))

    /// Speaks, calls `read_file`, then answers with what the tool returned. Notes each start.
    private func fakeCLI() throws -> LocalBrainLocator {
        let bin = directory.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = bin.appendingPathComponent("agy")
        try #"""
        #!/bin/sh
        printf '%s\n' "$$" >> "\#(directory.path)/pids"
        for last; do :; done
        printf '%s' "$last" > "\#(directory.path)/prompt"
        config=.agents/plugins/muster/mcp_config.json
        stat -f '%Lp' "$config" > "\#(directory.path)/mode"
        url=$(sed -E 's/.*"url":"([^"]*)".*/\1/' "$config")
        token=$(sed -E 's/.*"Authorization":"([^"]*)".*/\1/' "$config")
        echo '{"event":"step_update","step_update":{"step_type":"agent_response","state":"DONE","text_delta":"Looking. "}}'
        said=$(curl -s -H "Authorization: $token" -d '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"read_file","arguments":{"path":"a.txt"}}}' "$url" | sed -E 's/.*"text":"([^"]*)".*/\1/')
        echo "{\"event\":\"step_update\",\"step_update\":{\"step_type\":\"agent_response\",\"state\":\"DONE\",\"text_delta\":\"It says: $said\"}}"
        echo '{"event":"result","result":{"status":"SUCCESS","response":"done"}}'
        """#.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return LocalBrainLocator(folders: [bin])
    }

    private func provider() throws -> LocalBrainProvider {
        LocalBrainProvider(brain: .gemini, locator: try fakeCLI(), directory: runs)
    }

    private func note(_ name: String) -> String {
        (try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)) ?? ""
    }

    private var pids: [Int32] { note("pids").split(separator: "\n").compactMap { Int32($0) } }

    private func collect(_ provider: LocalBrainProvider, _ turns: [ChatTurn]) async throws -> (text: String, calls: [ToolCall]) {
        var text = "", calls: [ToolCall] = []
        for try await event in provider.stream(model: "", turns: turns, tools: [readFile]) {
            switch event {
            case let .text(piece): text += piece
            case let .toolCall(call): calls.append(call)
            default: break
            }
        }
        return (text, calls)
    }

    @Test(.needsAMac) func aCallLeavesAsAToolCallAndTheSameProcessGoesOnWithItsResult() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = try provider()
        var turns = [ChatTurn(role: .system, content: "Be brief."), ChatTurn(role: .user, content: "Read a.txt")]
        let first = try await collect(provider, turns)
        #expect(first.text == "Looking. ")
        let call = try #require(first.calls.first)
        #expect(first.calls.count == 1)
        #expect(call.name == "read_file")
        #expect(call.arguments == #"{"path":"a.txt"}"#)
        #expect(note("mode").hasPrefix("600"))
        #expect(note("prompt").contains("Be brief."))

        turns.append(ChatTurn(role: .assistant, content: first.text, toolCalls: [call]))
        turns.append(.toolResult(for: call, "blue"))
        let second = try await collect(provider, turns)
        #expect(second.text == "It says: blue")
        #expect(second.calls.isEmpty)
        #expect(pids.count == 1)
        // Its folder, with the server's token, goes with the run.
        #expect(try FileManager.default.contentsOfDirectory(atPath: runs.path).isEmpty)
    }

    @Test(.needsAMac) func wordsWrittenMeanwhileStartAgainWithTheWholeConversation() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = try provider()
        var turns = [ChatTurn(role: .user, content: "Read a.txt")]
        let call = try #require(try await collect(provider, turns).calls.first)
        turns.append(ChatTurn(role: .assistant, content: nil, toolCalls: [call]))
        turns.append(.toolResult(for: call, "blue"))
        turns.append(ChatTurn(role: .user, content: "Only the first line, please"))
        _ = try await collect(provider, turns)

        #expect(pids.count == 2)
        let prompt = note("prompt")
        #expect(prompt.contains(#"Asked to use read_file {"path":"a.txt"}."#))
        #expect(prompt.contains("Tool result: blue"))
        #expect(prompt.hasSuffix("Only the first line, please"))
        if let old = pids.first { await eventually { kill(old, 0) != 0 } }
    }

    @Test(.needsAMac) func droppingTheAnswerStopsTheProcess() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var provider: LocalBrainProvider? = try provider()
        _ = try await collect(try #require(provider), [ChatTurn(role: .user, content: "Read a.txt")])
        let pid = try #require(pids.first)
        #expect(kill(pid, 0) == 0)
        provider = nil
        await eventually { kill(pid, 0) != 0 }
        #expect(kill(pid, 0) != 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: runs.path).isEmpty)
    }

    @Test(.needsAMac) func onlyMustersServerIsAllowed() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        func write(_ path: String, _ text: String) throws {
            let file = directory.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        try write(".gemini/config/mcp_config.json", "{\"mcpServers\":{\"voices\":{\"url\":\"https://x.test\"},}, // theirs\n}")
        try write(".gemini/config/plugins/figma/mcp_config.json", #"{"mcpServers":{"figma":{}}}"#)
        try write(".gemini/antigravity-cli/mcp/seen_before/tool.json", "{}")
        try write(".gemini/antigravity-cli/mcp/muster_m/tool.json", "{}")
        let others = GeminiTools.otherServers(home: directory)
        #expect(others == ["figma", "figma_figma", "seen_before", "voices"])

        let data = Data(GeminiTools.settings(otherServers: others + ["muster_m"]).utf8)
        let settings = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let permissions = try #require(settings["permissions"] as? [String: [String]])
        #expect(settings["toolPermission"] as? String == "request-review")
        #expect(permissions["allow"] == ["mcp(muster_m/*)"])
        #expect(Set(permissions["deny"] ?? []) == [
            "read_file(*)", "write_file(*)", "read_url(*)", "execute_url(*)", "command(*)",
            "mcp(figma/*)", "mcp(figma_figma/*)", "mcp(seen_before/*)", "mcp(voices/*)",
        ])
    }

    @Test func longToolNamesFitGeminisLimitAndStayApart() {
        let long = String(repeating: "a", count: 60)
        let one = GeminiTools.exposedName(long + "1"), two = GeminiTools.exposedName(long + "2")
        #expect((GeminiTools.toolPrefix + one).count <= 64)
        #expect(one != two)
        #expect(one == GeminiTools.exposedName(long + "1"))
        #expect(GeminiTools.exposedName("read_file") == "read_file")
    }

    @Test func aSilentRunSaysWhy() {
        #expect(GeminiToolRun.silence(log: #"Error: --settings: unknown setting "toolPermission""#, status: 1).contains("agy update"))
        #expect(GeminiToolRun.silence(log: "a tool was auto-denied", status: 0).contains("switched off"))
    }

    // MARK: In the app

    /// Muster with one teammate on Gemini plan, whatever brains this build offers.
    @MainActor
    private func crew(_ provider: ScriptedProvider, fullAccess: Bool = false) throws -> (model: AppModel, agent: Agent) {
        let project = directory.appendingPathComponent("site")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try "hello".write(to: project.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        var state = AppState.initial()
        if !state.providers.contains(where: { $0.id == LocalBrain.gemini.providerID }) {
            state.providers.append(LocalBrain.gemini.preset())
        }
        state.agents[0].providerID = LocalBrain.gemini.providerID
        state.agents[0].model = ""
        state.agents[0].project = project.path
        state.agents[0].fullAccess = fullAccess
        try store.save(state)
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider })
        let agent = try #require(model.agents.first)
        try #require(agent.providerID == LocalBrain.gemini.providerID)
        return (model, agent)
    }

    @MainActor
    @Test func itWorksWithMustersToolsUnlessItHasItsOwn() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, agent) = try crew(ScriptedProvider([]))
        #expect(model.toolAccess(for: agent) == .muster)
        #expect(model.offersTools(to: agent))
        var full = agent
        full.fullAccess = true
        #expect(model.toolAccess(for: full) == .own)
        #expect(!model.offersTools(to: full))
        var other = agent
        other.providerID = LocalBrain.openCode.providerID
        #expect(model.toolAccess(for: other) == .none)
    }

    @MainActor
    @Test func itsOwnChatOffersTheProjectAndRunsItsCalls() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [.toolCall(ToolCall(id: "1", name: "read_file", arguments: #"{"path":"index.html"}"#))],
            [.text("It says hello.")],
        ])
        let (model, agent) = try crew(provider)
        model.send("What is in index.html?", to: agent.id)
        await model.waitForReply(agent.id)
        #expect(provider.received.first?.tools.contains { $0.name == "read_file" } == true)
        #expect(provider.received.last?.turns.contains { $0.role == .tool && $0.content?.contains("hello") == true } == true)
    }

    @MainActor
    @Test func aRoomGivesItTheFolderAndHearsItAfterEachCall() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [.toolCall(ToolCall(id: "1", name: "list_files", arguments: "{}"))],
            [.toolCall(ToolCall(id: "2", name: "react", arguments: #"{"emoji":"👍"}"#))],
            [.text("There is an index.html.")],
        ])
        let (model, agent) = try crew(provider)
        let room = model.addRoom(name: "Office", memberIDs: [agent.id])
        model.setRoomProject(directory.appendingPathComponent("site"), for: room.id)
        model.post("What is in the folder?", to: room.id)
        await model.waitForRoom(room.id)

        #expect(provider.received.count == 3)
        #expect(provider.received.first?.tools.map(\.name).contains("work_on_it") == true)
        #expect(provider.received.first?.turns.first?.content?.contains("gives this brain no tools") == false)
        #expect(provider.received[1].turns.last?.content?.contains("index.html") == true)
        let messages = model.room(room.id)?.messages ?? []
        #expect(messages.last?.content == "There is an index.html.")
        #expect(messages.first { $0.role == .user }?.reactions?.count == 1)
    }
}
