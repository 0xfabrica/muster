import Foundation

/// Wires Muster's local loopback MCP bridge so teammates running on local coding CLIs
/// (Claude Code, Codex, OpenCode) in `.ownTools` mode can still use Muster's crew tools:
/// handoffs, shared memory, room posts, and approval-gated Daytona cloud computers (ADR 0057).
extension AppModel {
    /// Starts (or reuses) the local loopback MCP bridge and returns a scoped endpoint for `agentID`.
    public func mcpBridgeEndpoint(for agentID: UUID) async -> MCPBridgeEndpoint? {
        if let existing = mcpBridge {
            return existing.endpoint(for: agentID)
        }
        let bridge = try? await MusterMCPBridge.start(
            listTools: { [weak self] callingID in
                await MainActor.run { self?.bridgeToolSpecs(for: callingID) ?? [] }
            },
            callTool: { [weak self] callingID, name, arguments in
                guard let self else { return ("Muster is closing.", true) }
                return await self.performBridgeTool(callingID: callingID, name: name, arguments: arguments)
            }
        )
        mcpBridge = bridge
        return bridge?.endpoint(for: agentID)
    }

    /// Stops the local loopback MCP bridge cleanly on app termination.
    public func shutdownMCPBridge() {
        mcpBridge?.stop()
        mcpBridge = nil
    }

    /// The Muster crew tools exposed to local coding CLIs over the loopback MCP bridge.
    func bridgeToolSpecs(for agentID: UUID) -> [ToolSpec] {
        guard let agent = agent(agentID) else { return [] }
        var specs: [ToolSpec] = [
            ToolSpec(
                name: "muster_list_crew",
                description: "List the other teammates in this Muster crew, their roles, and their models.",
                parameters: .object(["type": .string("object"), "properties": .object([:])]),
                mayRunInParallel: true
            ),
            ToolSpec(
                name: "muster_list_memories",
                description: "List facts remembered by you and shared across the Muster crew.",
                parameters: .object(["type": .string("object"), "properties": .object([:])]),
                mayRunInParallel: true
            ),
            ToolSpec(
                name: "muster_remember",
                description: "Save a short fact to Muster memory across conversations (personal or shared with the crew).",
                parameters: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "fact": .object(["type": .string("string"), "description": .string("One short fact in the third person.")]),
                        "share_with_crew": .object(["type": .string("boolean"), "description": .string("True to share with the whole crew.")]),
                    ]),
                    "required": .array([.string("fact")]),
                ])
            ),
        ]
        if rest.agents.count > 1 {
            var handoff = askTeammateTool(for: agent)
            handoff.name = "muster_ask_teammate"
            specs.append(handoff)
        }
        if var roomPost = postInRoomTool(for: agent) {
            roomPost.name = "muster_post_in_room"
            specs.append(roomPost)
        }
        if agent.daytonaEnabled && hasDaytonaAPIKey {
            var daytona = Self.daytonaTool
            daytona.name = "muster_daytona_computer"
            specs.append(daytona)
        }
        return specs
    }

    private func performBridgeTool(
        callingID: UUID, name: String, arguments: [String: JSONValue]
    ) async -> (text: String, isError: Bool) {
        guard let agent = agent(callingID) else {
            return ("Unknown teammate.", true)
        }
        let encodedArgs = (try? JSONEncoder().encode(JSONValue.object(arguments)))
            .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        let call = ToolCall(id: "mcp-\(UUID().uuidString)", name: name, arguments: encodedArgs)

        switch name {
        case "muster_list_crew":
            let others = rest.agents.filter { $0.id != callingID }
            guard !others.isEmpty else { return ("No other teammates in the crew yet.", false) }
            let list = others.map { other in
                let role = other.role.isEmpty ? "" : " — \(other.role)"
                return "- \(other.name)\(role) (\(ModelName.display(other.model)))"
            }.joined(separator: "\n")
            return (list, false)

        case "muster_list_memories":
            let text = memoryPrompt(for: agent) ?? "No saved memories yet."
            return (text, false)

        case "muster_remember":
            var normalized = arguments
            if normalized["share_with_crew"] == nil, let shared = normalized["shared"] {
                normalized["share_with_crew"] = shared
            }
            let memArgs = (try? JSONEncoder().encode(JSONValue.object(normalized)))
                .map { String(decoding: $0, as: UTF8.self) } ?? encodedArgs
            let mapped = ToolCall(id: call.id, name: "remember", arguments: memArgs)
            let result = useMemory(mapped, as: agent)
            return (result, result.hasPrefix("Error"))

        case "muster_ask_teammate":
            let mapped = ToolCall(id: call.id, name: "ask_teammate", arguments: encodedArgs)
            let result = await askTeammate(mapped, from: agent, depth: 0)
            return (result, result.hasPrefix("Error"))

        case "muster_post_in_room":
            let mapped = ToolCall(id: call.id, name: "post_in_room", arguments: encodedArgs)
            let result = postInRoom(mapped, as: agent)
            return (result, result.hasPrefix("Error"))

        case "muster_daytona_computer":
            guard agent.daytonaEnabled && hasDaytonaAPIKey else {
                return ("Daytona cloud computers are not enabled for \(agent.name).", true)
            }
            let mapped = ToolCall(id: call.id, name: "daytona_computer", arguments: encodedArgs)
            let result = await useDaytonaComputer(mapped, as: agent)
            return (result, result.hasPrefix("Error"))

        default:
            return ("Error: unknown Muster bridge tool `\(name)`.", true)
        }
    }
}
