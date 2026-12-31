import Foundation

/// Wires Muster's local loopback MCP bridge so teammates running on local coding CLIs
/// (Claude Code, Codex, OpenCode) in `.ownTools` mode can still use Muster's crew tools:
/// handoffs, shared memory, room posts, approval-gated Daytona cloud computers, and optional
/// Guide/Preview desktop tools routed through `DesktopBridgeAndRoutineRouter` (ADR 0057, ADR 0058).
extension AppModel {
    /// Starts (or reuses) the local loopback MCP bridge and returns a scoped endpoint for `agentID`.
    public func mcpBridgeEndpoint(for agentID: UUID) async -> MCPBridgeEndpoint? {
        guard worksOnThisMac(agentID) else { return nil }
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

    /// Opens a bridge-scoped Guide or Preview desktop session for `agentID` backed by `desktopRouter`.
    /// Never authorizes Background, Drive, raw capture or physical input (Phase 7).
    @discardableResult
    public func openDesktopBridgeSession(
        for agentID: UUID,
        mode: DesktopMode = .guide,
        duration: TimeInterval? = nil
    ) -> DesktopBridgeAccessGrant? {
        guard rest.computerUse, mode == .guide || mode == .preview, agent(agentID) != nil, worksOnThisMac(agentID) else {
            return nil
        }
        closeDesktopBridgeSession(for: agentID)
        guard let grant = desktopRouter.openBridgeSession(for: agentID, mode: mode, duration: duration) else {
            return nil
        }
        desktopModes[agentID] = mode
        activeDesktopSessions[agentID] = grant.sessionID
        activeBridgeGrantIDs[agentID] = grant.sessionID
        return grant
    }

    /// Closes bridge desktop access for `agentID` and invalidates its underlying session immediately.
    public func closeDesktopBridgeSession(for agentID: UUID) {
        if let sessionID = activeBridgeGrantIDs.removeValue(forKey: agentID) {
            desktopRouter.closeBridgeSession(sessionID, reason: "MCP bridge desktop session closed.")
            if activeDesktopSessions[agentID] == sessionID {
                activeDesktopSessions[agentID] = nil
            }
        }
    }

    /// Local coding brains receive the same routine tools only during their own active turn.
    private func bridgeWorkTools(for agent: Agent) -> [ToolSpec] {
        guard toolAccess(for: agent) == .own, currentTimeline[agent.id] != nil,
              desktopModes[agent.id]?.allowsMutation != false, activeDryRunRoutine[agent.id] == nil else { return [] }
        return Self.routineTools.filter { $0.name != "come_back_later" }
            + Self.draftTools.filter { $0.name == "draft_message" }
    }

    /// The Muster crew tools exposed to local coding CLIs over the loopback MCP bridge.
    public func bridgeToolSpecs(for agentID: UUID) -> [ToolSpec] {
        guard let agent = agent(agentID), agent.destination.isLocal else { return [] }
        let readOnlyMode = desktopModes[agentID].flatMap { $0.allowsMutation ? nil : $0 }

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
        ]

        if hasXReadAccess && (activeDryRunRoutine[agentID] == nil || agent.trustsWeb || agent.fullAccess) {
            for var spec in Self.xTools(for: agent) {
                spec.name = "muster_" + spec.name
                specs.append(spec)
            }
        }

        // Mutating crew tools are hidden in read-only Guide/Preview modes (ADR 0058).
        if readOnlyMode == nil && activeDryRunRoutine[agentID] == nil {
            for var spec in bridgeWorkTools(for: agent) {
                spec.name = "muster_" + spec.name
                specs.append(spec)
            }
            specs.append(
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
                )
            )
            if rest.agents.count > 1, (currentTimeline[agentID]?.depth ?? 0) < Self.maxHandoffDepth {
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
        }

        // Phase 7: Expose Guide & Preview desktop tools ONLY when Other apps is enabled and this
        // teammate has an active, unexpired Guide or Preview bridge grant or desktop mode.
        // Never expose raw capture or physical/mutating input primitives.
        if activeDryRunRoutine[agentID] == nil, rest.computerUse, let mode = desktopModes[agentID], mode == .guide || mode == .preview {
            let allowedBridgeDesktop: [(source: String, exposed: String)] = [
                ("list_open_apps", "muster_desktop_list_apps"),
                ("look_at_app", "muster_desktop_look"),
                ("point_at_control", "muster_desktop_point"),
                ("preview_action", "muster_desktop_preview"),
            ]
            for entry in allowedBridgeDesktop {
                if var spec = Self.computerTools.first(where: { $0.name == entry.source }) {
                    spec.name = entry.exposed
                    specs.append(spec)
                }
            }
        }
        return specs
    }

    func performBridgeTool(
        callingID: UUID, name: String, arguments: [String: JSONValue]
    ) async -> (text: String, isError: Bool) {
        guard let agent = agent(callingID) else {
            return ("Unknown teammate.", true)
        }
        guard agent.destination.isLocal else { return (DestinationPolicy.refusal(name), true) }

        if activeDryRunRoutine[callingID] != nil,
           !bridgeToolSpecs(for: callingID).contains(where: { $0.name == name }) {
            return ("Error: this routine is rehearsing.", true)
        }

        // Enforce Guide/Preview read-only restrictions on ALL bridge tools before dispatch (ADR 0058).
        if let mode = desktopModes[callingID], !mode.allowsMutation {
            if let canonical = Self.canonicalToolName(forBridgeTool: name),
               !DesktopPolicy.isToolAllowedInMode(canonical, isConnector: false, mode: mode) {
                return (DesktopPolicy.modeRefusalMessage(tool: name, mode: mode), true)
            }
        }

        let encodedArgs = (try? JSONEncoder().encode(JSONValue.object(arguments)))
            .map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        let call = ToolCall(id: "mcp-\(UUID().uuidString)", name: name, arguments: encodedArgs)

        if let spec = bridgeWorkTools(for: agent).first(where: { "muster_" + $0.name == name }) {
            let mapped = ToolCall(id: call.id, name: spec.name, arguments: encodedArgs)
            let result = spec.name == "draft_message" ? useDraft(mapped, as: agent) : useRoutines(mapped, as: agent)
            return (result, result.hasPrefix("Error"))
        }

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
            let depth = currentTimeline[callingID]?.depth ?? 0
            guard depth < Self.maxHandoffDepth else { return ("Error: maximum handoff depth reached.", true) }
            let result = await askTeammate(mapped, from: agent, depth: depth)
            return (result, result.hasPrefix("Error"))

        case "muster_post_in_room":
            let mapped = ToolCall(id: call.id, name: "post_in_room", arguments: encodedArgs)
            let result = postInRoom(mapped, as: agent)
            return (result, result.hasPrefix("Error"))

        case "muster_x_search_posts", "muster_x_user_posts", "muster_x_get_post":
            let canonical = String(name.dropFirst("muster_".count))
            let mapped = ToolCall(id: call.id, name: canonical, arguments: encodedArgs)
            let result = await useXTool(mapped, as: agent)
            return (result, result.hasPrefix("Error"))

        case "muster_daytona_computer":
            guard agent.daytonaEnabled && hasDaytonaAPIKey else {
                return ("Daytona cloud computers are not enabled for \(agent.name).", true)
            }
            let mapped = ToolCall(id: call.id, name: "daytona_computer", arguments: encodedArgs)
            let result = await useDaytonaComputer(mapped, as: agent)
            return (result, result.hasPrefix("Error"))

        case "muster_desktop_capture", "capture_window":
            if let grantSessionID = activeBridgeGrantIDs[callingID] {
                let outcome = desktopRouter.bridgeAttemptRawCapture(sessionID: grantSessionID, callingAgentID: callingID)
                return (Self.describeDesktopOutcome(outcome, userName: userName), true)
            }
            return ("MCP bridge does not expose raw capture primitives.", true)

        case "muster_desktop_click", "muster_desktop_type", "muster_desktop_press",
             "click_in_app", "type_in_app", "press_keys":
            return ("MCP bridge allows Guide and Preview desktop reads/guidance only; mutating desktop actions are denied.", true)

        case "muster_desktop_list_apps", "muster_desktop_look", "muster_desktop_point", "muster_desktop_preview":
            guard rest.computerUse,
                  let mode = desktopModes[callingID],
                  mode == .guide || mode == .preview else {
                return ("Other apps bridge access requires an active Guide or Preview session for \(agent.name).", true)
            }

            // Validate scoped bridge grant via `desktopRouter` (checks ownership, expiry and active state).
            let requestedSessionID: UUID?
            if case let .string(rawID) = arguments["session_id"] {
                guard let parsed = UUID(uuidString: rawID) else {
                    return ("Invalid desktop bridge session_id.", true)
                }
                requestedSessionID = parsed
            } else {
                requestedSessionID = nil
            }

            let sessionID: UUID
            if let requestedSessionID {
                sessionID = requestedSessionID
            } else if let existingGrantID = activeBridgeGrantIDs[callingID] {
                sessionID = existingGrantID
            } else if let opened = openDesktopBridgeSession(for: callingID, mode: mode) {
                sessionID = opened.sessionID
            } else {
                return ("Could not open Guide/Preview bridge session for \(agent.name).", true)
            }

            // Validate grant ownership, TTL expiry, and active session status through `desktopRouter`.
            guard let grant = desktopRouter.bridgeGrants[sessionID] else {
                return ("MCP bridge desktop session is closed or unknown.", true)
            }
            guard grant.agentID == callingID else {
                return ("Cross-teammate MCP bridge desktop calls are not allowed.", true)
            }
            if clock() > grant.expiresAt {
                closeDesktopBridgeSession(for: callingID)
                endDesktopSession(for: callingID, clearMode: true, dismissOverlay: true)
                return ("MCP bridge desktop session expired.", true)
            }
            guard let liveSession = desktopCoordinator.controller.session(sessionID),
                  liveSession.state.isActive,
                  liveSession.agentID == callingID else {
                closeDesktopBridgeSession(for: callingID)
                return ("MCP bridge desktop session is no longer active.", true)
            }

            let mappedName: String = switch name {
            case "muster_desktop_list_apps": "list_open_apps"
            case "muster_desktop_look": "look_at_app"
            case "muster_desktop_point": "point_at_control"
            default: "preview_action"
            }
            let mapped = ToolCall(id: call.id, name: mappedName, arguments: encodedArgs)
            let result = await useComputer(mapped, as: agent)
            // Bridge never forwards raw capture image bytes.
            return (result.text, result.text.hasPrefix("Error") || result.text.hasPrefix("Failed:"))

        default:
            return ("Error: unknown Muster bridge tool `\(name)`.", true)
        }
    }

    private static func canonicalToolName(forBridgeTool name: String) -> String? {
        switch name {
        case "muster_list_crew", "muster_list_memories":
            return nil // Pure read-only crew inspection.
        case "muster_remember":
            return "remember"
        case "muster_ask_teammate":
            return "ask_teammate"
        case "muster_post_in_room":
            return "post_in_room"
        case "muster_x_search_posts", "muster_x_user_posts", "muster_x_get_post":
            return nil // Pure read-only X research tools.
        case "muster_daytona_computer":
            return "daytona_computer"
        case "muster_desktop_list_apps":
            return "list_open_apps"
        case "muster_desktop_look":
            return "look_at_app"
        case "muster_desktop_point":
            return "point_at_control"
        case "muster_desktop_preview":
            return "preview_action"
        case "muster_desktop_click":
            return "click_in_app"
        case "muster_desktop_type":
            return "type_in_app"
        case "muster_desktop_press":
            return "press_keys"
        default:
            return name
        }
    }
}
