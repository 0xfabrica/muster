import Foundation
import MusterCore
import Testing

@MainActor
@Suite("Room synthesize and hand-off", .serialized)
struct RoomSynthesizeTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test func synthesizeRequiresTwoSpeakersAndAsksHost() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.demo())
        let leadProvider = ScriptedProvider([
            [.text("Lead: check nullability.")],
            [.text("Agreements: fix nullability. Disagreements: none. Checklist: 1. Guard line 14.")],
        ])
        let fleetProvider = ScriptedProvider([[.text("Fleet: agreed on line 14.")]])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { config, _ in
            if config.name == "Anthropic" { return leadProvider }
            if config.name == "OpenAI" { return fleetProvider }
            return ScriptedProvider(text: "ok")
        }
        let lead = try #require(model.agents.first { $0.name == "Lead" })
        let fleet = try #require(model.agents.first { $0.name == "Fleet" })
        let room = model.addRoom(name: "Audit", memberIDs: [lead.id, fleet.id])
        #expect(!model.canSynthesizeRoom(room.id))

        model.post("Everyone review the diff", to: room.id)
        await model.waitForRoom(room.id)
        #expect(model.canSynthesizeRoom(room.id))

        model.synthesizeRoom(room.id)
        await model.waitForRoom(room.id)

        let last = try #require(model.room(room.id)?.messages.last)
        #expect(last.author == lead.id)
        #expect(last.content.contains("Checklist"))
    }

    @Test func handOffRoomFixesAttachesProjectAndStartsTargetTeammate() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let repo = directory.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try store.save(AppState.demo())

        let fleetProvider = ScriptedProvider([[.text("Applied fix and ran tests.")]])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { config, _ in
            config.name == "OpenAI" ? fleetProvider : ScriptedProvider(text: "ok")
        }
        let lead = try #require(model.agents.first { $0.name == "Lead" })
        let fleet = try #require(model.agents.first { $0.name == "Fleet" })
        let room = model.addRoom(name: "PR #8", memberIDs: [lead.id, fleet.id], project: repo.path)
        model.post("Everyone inspect Retry.swift", to: room.id)
        await model.waitForRoom(room.id)

        model.handOffRoomFixes(room.id, to: fleet.id)
        await model.waitForReply(fleet.id)

        #expect(model.selectedAgentID == fleet.id)
        #expect(model.agent(fleet.id)?.projectURL?.lastPathComponent == "repo")
        let asked = fleetProvider.received.last?.turns.last?.content ?? ""
        #expect(asked.contains("Apply the agreed fixes from PR #8"))
        #expect(asked.contains("Recent discussion from PR #8"))
    }
}

@MainActor
@Suite("Dry-run routines", .serialized)
struct DryRunRoutineTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test func actionRoutinesStartInDryRunWithReadOnlyToolsUntilPromoted() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(Routine.looksLikeItActs("Draft email replies for bouncing invoices"))
        #expect(Routine.looksLikeItActs("Run tests and push branch"))
        #expect(!Routine.looksLikeItActs("Summarise today's bookings in three lines"))

        let now = Locked(Date())
        let provider = ScriptedProvider([
            [.text("Dry run: I would draft 2 payment reminders.")],
            [.text("Drafts created.")],
        ])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider }, clock: { now.value })
        let agent = try #require(model.agents.first)

        let readOnly = model.addRoutine(
            for: agent.id, title: "Morning brief", instructions: "Summarise today's bookings.",
            schedule: .daily(hour: 8)
        )
        #expect(!readOnly.dryRun)

        let acting = model.addRoutine(
            for: agent.id, title: "Chase invoices", instructions: "Draft email reminders for overdue invoices.",
            schedule: .daily(hour: 9)
        )
        #expect(acting.dryRun)

        model.runRoutineNow(acting.id)
        await model.waitForReply(agent.id)

        // First run: strictly read-only tools offered, marker flagged routineDryRun.
        let dryCall = try #require(provider.received.first)
        let dryToolNames = Set(dryCall.tools.map(\.name))
        #expect(!dryToolNames.contains("write_file"))
        #expect(!dryToolNames.contains("edit_file"))
        #expect(!dryToolNames.contains("run_command"))
        #expect(!dryToolNames.contains("draft_email"))
        #expect(dryToolNames.contains("read_file"))
        #expect(model.messages(for: agent.id).first { $0.routineID == acting.id }?.routineDryRun == true)

        // Promote out of dry run: full tools return on the next run.
        model.promoteRoutineFromDryRun(acting.id)
        #expect(model.routines(of: agent.id).first { $0.id == acting.id }?.dryRun == false)

        model.runRoutineNow(acting.id)
        await model.waitForReply(agent.id)
        let liveCall = try #require(provider.received.last)
        let liveToolNames = Set(liveCall.tools.map(\.name))
        #expect(liveToolNames.contains("write_file"))
        #expect(liveToolNames.contains("draft_email"))
    }
}

@MainActor
@Suite("Local loopback MCP bridge", .serialized)
struct MusterMCPBridgeTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    private func postJSON(_ url: URL, token: String?, body: [String: Any]) async throws -> (Int, [String: Any]) {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        return (status, json)
    }

    @Test(.needsAMac) func authenticatesListsToolsAndExecutesMemoryAndHandoffOverLoopback() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.demo())
        let fleetProvider = ScriptedProvider(text: "2 invoices still open.\nOutcome: done")
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { config, _ in
            config.name == "OpenAI" ? fleetProvider : ScriptedProvider(text: "ok")
        }
        defer { model.shutdownMCPBridge() }

        let lead = try #require(model.agents.first { $0.name == "Lead" })
        let endpoint = try #require(await model.mcpBridgeEndpoint(for: lead.id))

        // 1. Missing or wrong token is rejected with 401.
        let (unauthStatus, _) = try await postJSON(endpoint.url, token: "wrong-token", body: [
            "jsonrpc": "2.0", "id": 1, "method": "tools/list",
        ])
        #expect(unauthStatus == 401)

        // 2. initialize & tools/list succeed with the session bearer token.
        let (initStatus, initResp) = try await postJSON(endpoint.url, token: endpoint.token, body: [
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
        ])
        #expect(initStatus == 200)
        #expect((initResp["result"] as? [String: Any])?["protocolVersion"] as? String == "2024-11-05")

        let (listStatus, listResp) = try await postJSON(endpoint.url, token: endpoint.token, body: [
            "jsonrpc": "2.0", "id": 2, "method": "tools/list",
        ])
        #expect(listStatus == 200)
        let tools = ((listResp["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
        let names = Set(tools.compactMap { $0["name"] as? String })
        #expect(names.contains("muster_list_crew"))
        #expect(names.contains("muster_remember"))
        #expect(names.contains("muster_ask_teammate"))

        // 3. muster_remember saves a real shared memory in AppModel.
        let (memStatus, _) = try await postJSON(endpoint.url, token: endpoint.token, body: [
            "jsonrpc": "2.0", "id": 3, "method": "tools/call",
            "params": ["name": "muster_remember", "arguments": ["fact": "Always run swift test before pushing", "share_with_crew": true]],
        ])
        #expect(memStatus == 200)
        #expect(model.state.memories.contains { $0.isShared && $0.text.contains("Always run swift test before pushing") })

        // 4. muster_ask_teammate executes a real handoff to Fleet.
        let (askStatus, askResp) = try await postJSON(endpoint.url, token: endpoint.token, body: [
            "jsonrpc": "2.0", "id": 4, "method": "tools/call",
            "params": ["name": "muster_ask_teammate", "arguments": ["teammate": "Fleet", "message": "Invoice status?"]],
        ])
        #expect(askStatus == 200)
        let content = (((askResp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first)?["text"] as? String ?? ""
        #expect(content.contains("2 invoices still open."))
    }

    @Test func localBrainCLIArgumentsWireBridgeOnlyInOwnToolsMode() {
        let bridge = MCPBridgeEndpoint(url: URL(string: "http://127.0.0.1:43210/mcp/test")!, token: "secret-tok")

        // Claude Code
        let claudeOwn = LocalBrain.claudeCode.arguments(
            model: "sonnet", system: nil, prompt: "hi", access: .ownTools,
            claudeMCPConfigPath: "/tmp/m.json", mcpBridge: bridge
        )
        #expect(claudeOwn.contains("--mcp-config"))
        #expect(claudeOwn.contains("/tmp/m.json"))
        let claudeChat = LocalBrain.claudeCode.arguments(
            model: "sonnet", system: nil, prompt: "hi", access: .chat,
            claudeMCPConfigPath: "/tmp/m.json", mcpBridge: bridge
        )
        #expect(!claudeChat.contains("--mcp-config"))

        // Codex
        let codexOwn = LocalBrain.codex.arguments(model: "", system: nil, prompt: "hi", access: .ownTools, mcpBridge: bridge)
        #expect(codexOwn.contains { $0.contains("mcp_servers.muster.url") })
        #expect(LocalBrain.codex.environment(for: .ownTools, mcpBridge: bridge)["MUSTER_MCP_TOKEN"] == "secret-tok")
        #expect(LocalBrain.codex.environment(for: .chat, mcpBridge: bridge).isEmpty)

        // OpenCode
        let openCodeEnv = LocalBrain.openCode.environment(for: .ownTools, mcpBridge: bridge)["OPENCODE_CONFIG_CONTENT"] ?? ""
        #expect(openCodeEnv.contains("http://127.0.0.1:43210/mcp/test"))
    }
}
