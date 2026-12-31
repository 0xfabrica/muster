import Foundation

extension AppModel {
    /// Maximum read-only tool calls started concurrently in one wave.
    static let maxParallelToolCalls = 8

    /// Runs one step's tool calls and returns their results in the order they were called.
    /// Consecutive calls marked parallel-safe on their `ToolSpec` run together in bounded waves.
    /// Other calls run alone, in order, because they may affect later calls or wait for the person.
    /// Handoffs to different teammates then run in parallel, so each card fills in as its teammate finishes.
    func runTools(
        _ calls: [ToolCall], from asker: Agent, scope: AnswerScope, depth: Int, connectors: [String: ConnectorToolRef],
        knownTools: Set<String>, parallelReads: Set<String>
    ) async -> [ToolExecutionResult] {
        var results = Array(repeating: ToolExecutionResult.text("Stopped."), count: calls.count)
        guard scope.agentID == asker.id, canContinue(scope) else { return results }
        let handoffs = Set(calls.indices.filter { calls[$0].name == "ask_teammate" })
        var batch: [Int] = []
        func flush() async {
            guard !batch.isEmpty else { return }
            let queued = batch
            batch = []
            for start in stride(from: 0, to: queued.count, by: Self.maxParallelToolCalls) {
                guard canContinue(scope) else { return }
                let wave = queued[start..<min(start + Self.maxParallelToolCalls, queued.count)]
                let running = wave.map { index in
                    let call = calls[index]
                    return (index, Task { @MainActor in
                        await self.runTool(call, from: asker, scope: scope, depth: depth, connectors: connectors, knownTools: knownTools)
                    })
                }
                await withTaskCancellationHandler {
                    for (index, task) in running { results[index] = await task.value }
                } onCancel: {
                    for (_, task) in running { task.cancel() }
                }
            }
        }
        for index in calls.indices where !handoffs.contains(index) {
            guard canContinue(scope) else { return results }
            let call = calls[index]
            if connectors[call.name] == nil, parallelReads.contains(call.name) {
                batch.append(index)
                continue
            }
            await flush()
            results[index] = await runTool(call, from: asker, scope: scope, depth: depth, connectors: connectors, knownTools: knownTools)
        }
        await flush()
        guard canContinue(scope) else { return results }
        // One task per handoff; stopping the asker stops them all.
        let running = handoffs.sorted().map { index in
            let call = calls[index]
            return (index, Task { @MainActor in
                await self.runTool(
                    call, from: asker, scope: scope, depth: depth, connectors: connectors, knownTools: knownTools
                )
            })
        }
        await withTaskCancellationHandler {
            for (index, task) in running { results[index] = await task.value }
        } onCancel: {
            for (_, task) in running { task.cancel() }
        }
        return results
    }

    /// Runs one tool call, with its bar on the answer's timeline.
    private func runTool(
        _ call: ToolCall, from asker: Agent, scope: AnswerScope, depth: Int, connectors: [String: ConnectorToolRef],
        knownTools: Set<String>
    ) async -> ToolExecutionResult {
        guard canContinue(scope) else { return .text("Stopped.") }
        guard let timelineID = currentTimeline[asker.id]?.id else {
            return await performTool(call, from: asker, scope: scope, depth: depth, connectors: connectors, knownTools: knownTools)
        }
        let detail = TimelineLog.detail(of: call)
        let handoff = call.name == "ask_teammate"
        let span = timelines.open(
            handoff ? .handoff : .tool, in: timelineID, agentID: asker.id, depth: depth,
            title: handoff ? "Ask \(detail)" : call.name, detail: handoff ? "" : detail, at: clock()
        )
        let result = await performTool(call, from: asker, scope: scope, depth: depth, connectors: connectors, knownTools: knownTools)
        timelines.close(span, in: timelineID, at: clock(), failed: result.text.hasPrefix("Error"))
        return result
    }

    private func performTool(
        _ call: ToolCall, from asker: Agent, scope: AnswerScope, depth: Int, connectors: [String: ConnectorToolRef],
        knownTools: Set<String>
    ) async -> ToolExecutionResult {
        // Guide and Preview modes allow zero mutations through any tool, including connectors,
        // workspace writes, commands and handoffs (ADR 0058).
        guard canContinue(scope) else { return .text("Stopped.") }
        if isServer, scope.destination.isLocal { return .text("Error: \(DestinationError.nowhereHere.localizedDescription)") }
        // Before anything else, and whatever was offered: away from this Mac only what runs there.
        let isServerTool = isServer && scope.destination.remote != nil && DestinationPolicy.serverTools.contains(call.name) && connectors[call.name] == nil
        guard isServerTool || DestinationPolicy.allows(call.name, isConnector: connectors[call.name] != nil, on: scope.destination) else {
            return .text(DestinationPolicy.refusal(call.name))
        }
        // Remember the call for the approval card this step may show, so it can outlive a quit
        // (ADR 0064). Cleared when the tool ends; parallel reads never show a card.
        activeToolCall[asker.id] = call
        activeToolDepth[asker.id] = depth
        defer {
            activeToolCall[asker.id] = nil
            activeToolDepth[asker.id] = nil
        }
        if let mode = scope.mode,
           !DesktopPolicy.isToolAllowedInMode(call.name, isConnector: connectors[call.name] != nil, mode: mode) {
            return .text(DesktopPolicy.modeRefusalMessage(tool: call.name, mode: mode))
        }
        // A deferred tool runs only once loaded; until then the call explains itself and nothing
        // runs, not even an approval card (ADR 0040).
        guard knownTools.contains(call.name) else {
            if deferredCatalog[asker.id]?.contains(where: { $0.name == call.name }) == true {
                return .text("Error: `\(call.name)` is deferred. Call tool_search with select:\(call.name) first.")
            }
            return .text("Error: no tool named `\(call.name)`. Available tools: \(knownTools.sorted().joined(separator: ", ")).")
        }
        if let connector = connectors[call.name] {
            return .text(await useConnector(connector, call: call, as: asker))
        }
        switch call.name {
        case "daytona_computer": return .text(await useDaytonaComputer(call, as: asker))
        case "tool_search": return .text(searchTools(call, as: asker))
        case "connector_tool_details":
            struct Arguments: Decodable { let tools: [String]? }
            let names = (try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)))?.tools ?? []
            let details = connectorDetails[asker.id] ?? [:]
            let found = names.compactMap { details[$0] }
            guard !found.isEmpty else { return .text("No connector tool by those names. Use names from the list in your instructions.") }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return .text(found.map { spec in
                let schema = (try? encoder.encode(spec.parameters)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                return "\(spec.name): \(spec.description)\nArguments: \(schema)"
            }.joined(separator: "\n\n"))
        case "use_connector_tool":
            struct Arguments: Decodable { let tool: String?; let arguments: JSONValue? }
            let parsed = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8))
            guard let name = parsed?.tool, let connector = connectors[name] else {
                return .text("No connector tool called \(parsed?.tool ?? "that"). Use a name from the list in your instructions.")
            }
            let arguments = (try? JSONEncoder().encode(parsed?.arguments ?? .object([:]))).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            return .text(await useConnector(connector, call: ToolCall(id: call.id, name: name, arguments: arguments), as: asker))
        case "ask_teammate":
            guard depth < Self.maxHandoffDepth else {
                return .text("Error: maximum handoff depth reached; answer directly instead of handing off further.")
            }
            return .text(await askTeammate(call, from: asker, depth: depth))
        case "stop_handoff": return .text(useStopHandoff(call, as: asker))
        case "update_plan": return .text(usePlan(call, as: asker))
        case "read_output": return .text(await useReadOutput(call, as: asker))
        case "search_history", "read_history": return .text(useHistory(call, as: asker))
        case "job_output", "job_kill", "job_list": return .text(isServer ? await useServerJobs(call, as: asker) : await useJobs(call, as: asker))
        case "list_files", "find_files", "read_file", "write_file", "edit_file", "search_files", "read_git", "run_command", "read_web":
            return .text(await useWorkspace(call, as: asker, at: scope.destination))
        case "remember", "forget":
            return .text(useMemory(call, as: asker))
        case "scratchpad_list", "scratchpad_add", "scratchpad_update", "scratchpad_remove":
            return .text(useScratchpad(call, as: asker))
        case "schedule_routine", "list_routines", "update_routine", "cancel_routine", "come_back_later":
            return .text(useRoutines(call, as: asker))
        case "use_skill", "read_skill_file":
            return .text(useSkill(call, as: asker))
        case "draft_email", "draft_message":
            return .text(useDraft(call, as: asker))
        case "x_search_posts", "x_user_posts", "x_get_post":
            return .text(await useXTool(call, as: asker))
        case "calendar_events", "add_calendar_event", "list_reminders", "add_reminder", "find_contact":
            return .text(await useMacApp(call, as: asker))
        case "gmail_search", "gmail_read", "gmail_draft", "gcal_events", "gcal_add",
             "drive_search", "drive_read", "docs_read", "sheets_read", "sheets_append":
            return .text(await useGoogle(call, as: asker))
        case "ask_choices":
            guard depth == 0 else { return .text("Error: `ask_choices` is only available in your direct chat, not during a handoff.") }
            return .text(askChoices(call, as: asker))
        case "request_ship_pr":
            guard depth == 0 else { return .text("Error: `request_ship_pr` is only available in your direct chat, not during a handoff.") }
            return .text(await useShipPR(call, as: asker))
        case "voice_note":
            return .text(await useVoice(call, as: asker))
        case "react":
            guard depth == 0 else { return .text("Error: `react` is only available in your direct chat, not during a handoff.") }
            return .text(useReaction(call, as: asker))
        case "post_in_room":
            guard depth == 0 else { return .text("Error: `post_in_room` is only available in your direct chat, not during a handoff.") }
            return .text(postInRoom(call, as: asker))
        case "enter_computer_mode":
            return .text(await useComputerMode(call, as: asker, depth: depth))
        case "list_open_apps", "look_at_app", "capture_window", "point_at_control", "preview_action", "click_in_app", "type_in_app", "press_keys", "hand_over":
            return await useComputer(call, as: asker)
        case "open_app", "open_url", "drive_move", "drive_click", "drive_drag", "drive_scroll", "drive_type", "drive_key", "capture_screen_frame", "arm_trigger_action", "disarm_trigger_action":
            guard isFullLiveDriveAuthorizedForActiveRun(agentID: asker.id, scope: scope) else {
                return .text("Refused: `\(call.name)` is available only during an active Full Live / Drive session.")
            }
            return await useFullLiveTool(call, as: asker)
        case "list_logins", "ask_for_login", "fill_login", "list_cards", "fill_card", "list_addresses", "fill_address":
            return .text(await useVault(call, as: asker))
        case "make_image":
            return .text(await useImageMaker(call, as: asker))
        case "show_table", "show_chart", "show_document":
            return .text(useData(call, as: asker))
        default: return .text("Error: no tool named `\(call.name)`. Available tools: \(knownTools.sorted().joined(separator: ", ")).")
        }
    }

    /// Ends a handoff answer cut off by the step limit, so the asker never takes it for finished.
    static func stepLimitNote(_ name: String) -> String {
        "[\(name) reached its step limit; this answer is incomplete.]"
    }

    /// What the teammate answering a handoff is asked to end with: one line the harness reads,
    /// instead of guessing from prose whether the work is done (ADR 0054).
    var outcomeRequest: String {
        let words = HandoffOutcome.Kind.allCases.map { "`Outcome: \($0.word)`" }.joined(separator: ", ")
        return """
        [Muster harness] End your answer with one last line, exactly one of: \(words). After \
        unfinished, say what remains; after blocked, what is missing; after needs decision, the one \
        question only \(userName) can answer; after nothing to do, why. For example: \
        `Outcome: blocked — the bank login expired`.
        """
    }

    func askTeammate(_ call: ToolCall, from asker: Agent, depth: Int) async -> String {
        struct Arguments: Decodable {
            let teammate: String
            let message: String
            let background: Bool?
            let replaceRoutineIDs: [UUID]?
            enum CodingKeys: String, CodingKey {
                case teammate, message, background
                case replaceRoutineIDs = "replace_routine_ids"
            }
        }
        guard let arguments = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)) else {
            return "The arguments were not valid JSON with `teammate` and `message`."
        }
        let others = rest.agents.filter { $0.id != asker.id }
        guard let target = others.first(where: {
            $0.name.compare(arguments.teammate, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) else {
            return "Nobody called \(arguments.teammate). Your teammates are: \(others.map(\.name).joined(separator: ", "))."
        }
        // Work does not pass between this Mac and a remote workspace, either way: what comes back
        // from another machine would reach a teammate that can act here.
        guard worksOnThisMac(asker.id), worksOnThisMac(target.id) else {
            return "Error: \(worksOnThisMac(target.id) ? asker.name : target.name) works in a remote workspace, where handoffs are not available."
        }
        guard !isStreaming(target.id) else {
            return "\(target.name) is busy with something else right now. Do it yourself or ask again later."
        }
        let senderScope = answerScope(for: asker.id)
        let targetScope = answerScope(for: target.id)
        var context = outcomeRequest
        if let ids = arguments.replaceRoutineIDs, !ids.isEmpty {
            let originals = routines(of: asker.id).filter { ids.contains($0.id) }
            guard depth == 0, arguments.background != true, ids.count == originals.count,
                  Set(ids).count == ids.count, originals.allSatisfy({ $0.enabled && $0.schedule.kind != .once }),
                  others.filter({ $0.name.compare(arguments.teammate, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }).count == 1
            else { return "Error: use a direct, synchronous handoff and unique IDs of your active recurring routines." }
            routineProposals[target.id] = RoutineProposal(originals: originals)
            context += "\n[Muster] Use schedule_routine for each replacement. They are proposals until you finish with Outcome: done and any hold passes. Do not promise activation or edit other schedules."
        }
        if arguments.background == true {
            return startBackgroundHandoff(asker: asker, target: target, message: arguments.message, depth: depth)
        }

        // The card in the asker's conversation, and the message in the teammate's.
        let card = ChatMessage(
            role: .assistant, content: "",
            handoff: Handoff(teammateID: target.id, request: arguments.message)
        )
        append(card, to: asker.id)
        appendHandoffRequest(card, from: asker.id, to: target.id, context: context)

        streamingAgentIDs.insert(target.id)
        if let timeline = currentTimeline[asker.id] { currentTimeline[target.id] = (timeline.id, depth + 1) }
        let answer: String
        let targetWasCurrent: Bool
        do {
            defer {
                currentTimeline[target.id] = nil
                // Clear per-turn computer-use approvals, mode and generations so a handoff never leaks grants.
                endDesktopSession(for: target.id, clearMode: true, dismissOverlay: true)
                streamingAgentIDs.remove(target.id)
                state.updateConversation(for: target.id) { conversation in
                    conversation.messages.removeAll { $0.role == .assistant && $0.isBlank }
                }
            }
            answer = await respond(target.id, depth: depth + 1)
            targetWasCurrent = canContinue(targetScope)
        }
        let proposal = routineProposals.removeValue(forKey: target.id)
        // If the person messaged this teammate while it was busy in a handoff, answer them now.
        answerWhatWaited(for: target.id)
        save()

        let failed = answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let holds = target.holdsWork && !failed && !Task.isCancelled
        var (reply, outcome) = HandoffOutcome.split(answer)
        // Out of steps is unfinished whatever the teammate meant to write.
        if answer.hasSuffix(Self.stepLimitNote(target.name)) {
            (reply, outcome) = (answer, HandoffOutcome(.unfinished, detail: "ran out of steps"))
        }
        updateMessage(card.id, in: asker.id) {
            $0.handoff?.reply = failed ? nil : reply
            $0.handoff?.failed = failed
            $0.handoff?.outcome = failed ? nil : outcome
            if holds { $0.handoff?.hold = .waiting }
        }
        func finishTransfer(_ accepted: Bool) -> String {
            guard let proposal else { return "" }
            let valid = accepted && canContinue(senderScope) && targetWasCurrent
            let change = finishRoutineHandoff(proposal, from: asker.id, to: target.id, cardID: card.id, accepted: valid)
            updateMessage(card.id, in: asker.id) { $0.handoff?.routineHandoff = change }
            save()
            return "\n[Muster] " + change.result
        }
        if Task.isCancelled { return "Stopped before \(target.name) answered." + finishTransfer(false) }
        if failed { return "\(target.name) could not answer (their model failed or returned nothing)." + finishTransfer(false) }
        if holds {
            // The asker waits here, on the card, until the person passes the answer on or keeps it.
            save()
            let passed = await requestApproval(for: card.id, agentID: asker.id)
            updateMessage(card.id, in: asker.id) { $0.handoff?.hold = passed ? .passed : .kept }
            save()
            guard passed else {
                return "\(userName) kept \(target.name)'s answer back. Do not use it or ask again; tell them where things stand and stop." + finishTransfer(false)
            }
        }
        return handoffResult(reply, outcome: outcome, from: target) + finishTransfer(outcome?.kind == .done && !reply.isEmpty)
    }

    /// What the asker reads of a teammate's answer: the reply, its outcome, and what the outcome
    /// leaves for the person. The same words whether the asker waited or not (ADR 0054, ADR 0065).
    func handoffResult(_ reply: String, outcome: HandoffOutcome?, from target: Agent) -> String {
        guard let outcome else { return reply }
        var result = reply + "\n\n[Outcome: \(outcome.line)]"
        switch outcome.kind {
        case .needsDecision:
            result += "\n[Muster harness] Only \(userName) can decide this. Put \(target.name)'s question to them in your answer, as it is; do not decide it for them or ask \(target.name) again until they answer."
        case .blocked:
            result += "\n[Muster harness] Tell \(userName) what is missing and the smallest thing they can do about it; do not work around it."
        case .done, .unfinished, .nothingToDo:
            break
        }
        return result
    }

    var teammateNames: [UUID: String] {
        Dictionary(uniqueKeysWithValues: rest.agents.map { ($0.id, $0.name) })
    }

    // MARK: Deferred tools

    /// Loads deferred tools for the rest of the conversation and hands back their schemas.
    private func searchTools(_ call: ToolCall, as agent: Agent) -> String {
        struct Arguments: Decodable { let query: String? }
        let query = (try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)))?.query ?? ""
        let catalog = deferredCatalog[agent.id] ?? []
        let (found, missing) = ToolCatalog.search(query, among: catalog)
        guard !found.isEmpty else {
            return "Nothing matched \(query.isEmpty ? "that" : "“\(query)”"). Tools you can load: \(catalog.map(\.name).joined(separator: ", "))."
        }
        state.updateConversation(for: agent.id) { conversation in
            var loaded = conversation.loadedTools ?? []
            for tool in found where !loaded.contains(tool.name) { loaded.append(tool.name) }
            conversation.loadedTools = loaded
        }
        save()
        var text = "Loaded for this conversation; call them directly from now on.\n\n" + ToolCatalog.describe(found)
        if !missing.isEmpty { text += "\n\nNo tool called: \(missing.joined(separator: ", "))." }
        return text
    }

    private func useReaction(_ call: ToolCall, as agent: Agent) -> String {
        struct Arguments: Decodable { let emoji: String? }
        let emoji = (try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)))?.emoji?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard Reaction.isEmoji(emoji) else { return "react takes one emoji, nothing else." }
        let messages = conversations.conversation(for: agent.id).messages
        guard let target = messages.last(where: { $0.role == .user && $0.author == nil && $0.routineID == nil }) else {
            return "There is no message from the person to react to."
        }
        guard target.reactions?.contains(Reaction(emoji: emoji, author: agent.id)) != true else {
            return "You already reacted \(emoji)."
        }
        updateMessage(target.id, in: agent.id) { $0.toggleReaction(emoji, author: agent.id) }
        save()
        return "Reacted \(emoji) to their message."
    }

    func askTeammateTool(for agent: Agent) -> ToolSpec {
        let names = rest.agents.filter { $0.id != agent.id && $0.destination.isLocal }.map { JSONValue.string($0.name) }
        return ToolSpec(
            name: "ask_teammate",
            description: "Hand a question or a piece of work to a teammate. They answer with their own model, instructions and memory, and their answer comes back to you. Set background to true for long work that should not block you: the call returns at once and their answer comes later as a message in this chat.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "teammate": .object([
                        "type": .string("string"),
                        "enum": .array(names),
                        "description": .string("Which teammate."),
                    ]),
                    "message": .object([
                        "type": .string("string"),
                        "description": .string("What you need from them, with the context they need."),
                    ]),
                    "replace_routine_ids": .object([
                        "type": .string("array"), "items": .object(["type": .string("string")]),
                        "description": .string("For an ongoing takeover only, list your overlapping active recurring IDs from list_routines. Wait for the reply. Muster pauses them only when the teammate schedules replacements and completes the handoff."),
                    ]),
                    "background": .object([
                        "type": .string("boolean"),
                        "description": .string("True to keep working while they answer; false or left out waits for their answer now."),
                    ]),
                ]),
                "required": .array([.string("teammate"), .string("message")]),
            ])
        )
    }
}
