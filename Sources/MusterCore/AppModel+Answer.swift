import Foundation

extension AppModel {
    /// Runs one teammate until it has answered its conversation: streams text, carries out the
    /// handoffs it asks for, and feeds the answers back until it stops calling tools.
    /// Returns everything it wrote, for whoever asked.
    func respond(_ agentID: UUID, depth: Int) async -> String {
        guard let agent = agent(agentID) else { return "" }
        // The asked teammate starts a timeline; one handed work adds to its asker's (ADR 0046).
        let timelineID: UUID
        if depth > 0, let asker = currentTimeline[agentID] {
            timelineID = asker.id
        } else {
            timelineID = timelines.begin(agentID: agentID, at: clock())
            currentTimeline[agentID] = (timelineID, depth)
        }
        defer {
            if depth == 0 {
                timelines.finish(timelineID, at: clock())
                currentTimeline[agentID] = nil
            }
        }
        await waitForKeys()
        if Task.isCancelled { return "" }
        guard let config = provider(agent.providerID) else {
            let notice = ChatMessage(role: .assistant, content: "", isError: true)
            append(notice, to: agentID)
            fail(notice.id, agentID, "This teammate has no provider. Pick one in its settings.")
            return ""
        }
        if needsKey(agent) {
            let notice = ChatMessage(role: .assistant, content: "", isError: true)
            append(notice, to: agentID)
            fail(notice.id, agentID, "\(agent.name) needs your \(config.name) key. Add it in Settings (⌘,).")
            return ""
        }
        if config.id == ChatGPTPlan.providerID, rest.chatGPT?.isSignedIn != true {
            let notice = ChatMessage(role: .assistant, content: "", isError: true)
            append(notice, to: agentID)
            fail(notice.id, agentID, "Sign in to your ChatGPT plan in Settings.")
            return ""
        }
        if !offersTools(to: agent), agent.daytonaEnabled,
           let platform = pendingDaytonaSetupPlatform(for: agentID) {
            let result = await createDaytonaComputer(for: agent, platform: platform)
            append(ChatMessage(role: .assistant, content: result), to: agentID)
            save()
            return result
        }
        let access = toolAccess(for: agent)
        // A full-access local coding tool works in the project with its own tools; every other
        // brain gets the provider Muster built for it (ADR 0034).
        var client: any ChatProvider
        if access == .own, let brain = LocalBrain(providerID: config.id), let project = agent.projectURL {
            let bridge = await mcpBridgeEndpoint(for: agentID)
            client = LocalBrainProvider(
                brain: brain, directory: project, access: .ownTools,
                attachmentsDirectory: FileManager.default.temporaryDirectory
                    .appendingPathComponent("Muster brains/\(brain.command)"),
                mcpBridge: bridge
            )
        } else {
            client = self.client(for: config)
        }
        var brainModel = agent.model
        if config.id == LocalBrain.openCode.providerID, LocalBrain.isOpenCodeFreeSelection(agent.model) {
            if let current = await resolveOpenCodeModel(for: config, selected: agent.model, updating: agent) {
                brainModel = current
            } else {
                let notice = ChatMessage(role: .assistant, content: "", isError: true)
                append(notice, to: agentID)
                fail(notice.id, agentID, "OpenCode did not list an active free model. Sign in to OpenCode and try again.")
                save()
                return ""
            }
        }
        var brainName = config.name
        var onBackup = false
        let canHandOff = depth < Self.maxHandoffDepth && rest.agents.count > 1
        // Start connectors and advertise Muster tools only when this brain uses Muster's harness.
        let lent = depth == 0 ? lentConnectors.removeValue(forKey: agentID) ?? [] : []
        let connectorToolset: ConnectorToolset
        if access == .muster {
            connectorToolset = await toolset(for: agent, lent: lent)
        } else {
            connectorToolset = .empty
        }
        connectorDetails[agentID] = connectorToolset.details
        if Task.isCancelled { return "" }
        let isDryRun = depth == 0 && activeDryRunRoutine[agentID] != nil
        let hasGitProject = agent.projectURL.map(Git.isRepository) == true
        // Rare tools wait by name until the teammate loads them with tool_search (ADR 0040).
        let rare = access == .muster && !isDryRun
            ? macAppTools + (rest.computerUse ? Self.computerTools + Self.vaultTools : []) + Self.dataTools + Self.voiceTools
                + (depth == 0 && !hasGitProject ? [Self.shipPRTool] : [])
            : []
        let deferred = access == .muster && !isDryRun && !offersEveryTool ? rare.map(DeferredTool.init) : []
        deferredCatalog[agentID] = deferred
        let fullAlways: [ToolSpec] = access == .muster
            ? Self.workspaceTools(for: agent) + Self.jobTools + [Self.planTool, Self.readOutputTool]
                + Self.memoryTools + Self.routineTools
                + Self.draftTools
                + (hasGitProject ? [Self.gitTool] + (depth == 0 ? [Self.shipPRTool] : []) : [])
                + (depth == 0 ? [Self.choiceTool, Self.reactTool] : [])
                + googleTools(for: agent)
                + (skills(of: agent).isEmpty ? [] : Self.skillTools)
                + connectorToolset.specs
                + (agent.daytonaEnabled && hasDaytonaAPIKey ? [Self.daytonaTool] : [])
                + (canHandOff ? [askTeammateTool(for: agent)] : [])
                + (depth == 0 ? postInRoomTool(for: agent).map { [$0] } ?? [] : [])
                + (offersEveryTool ? rare : [])
                + (deferred.isEmpty ? [] : [ToolCatalog.searchTool])
            : []
        // During a dry-run routine, only read-only tools are offered so nothing can write, run,
        // send, or stall on an approval card (ADR 0056).
        let always: [ToolSpec] = isDryRun
            ? fullAlways.filter(\.mayRunInParallel)
            : fullAlways
        var loaded = Set(conversations.conversation(for: agentID).loadedTools ?? [])
        // Keep deferred tools in deterministic name order so provider prompt caches stay hot.
        func offered() -> [ToolSpec] {
            always + deferred.filter { loaded.contains($0.name) }.sorted { $0.name < $1.name }.map(\.spec)
        }
        var tools = offered()
        var knownTools = Set(tools.map(\.name))
        // The conversation already holds anything written mid-answer.
        if depth == 0 { steering[agentID] = nil }
        activePlanCards.removeValue(forKey: agentID)
        var turns = conversations.conversation(for: agentID).turns(
            instructions: systemPrompt(
                for: agent, canHandOff: canHandOff, connectorNotes: connectorToolset.notes, access: access
            ),
            names: teammateNames
        )
        showPictures(in: &turns, to: config)
        var advertised = access == .muster ? ToolCatalog.advertisement(deferred.filter { !loaded.contains($0.name) }) : ""
        if !advertised.isEmpty, let system = turns.first, system.role == .system {
            turns[0].content = (system.content ?? "") + "\n\n" + advertised
        }
        Self.insertContext(recallPrompt(for: agent, in: nil), into: &turns)
        // A plan outlives the message window: the model reads it at the start of every step.
        if let plan = Plan.latest(in: conversations.conversation(for: agentID).messages) {
            turns.append(ChatTurn(role: .user, content: "[Muster harness] \(plan.standing)"))
        }
        if depth == 0, let beat = beating[agentID] {
            turns.append(ChatTurn(role: .user, content: "[Muster harness] \(beat)"))
        }
        // Said once, to the first answer after the restart: a step cut off mid-run may have done
        // its work, and doing it again blindly could send, write or charge twice (ADR 0055).
        if let cutOff = conversations.conversation(for: agentID).cutOff, !cutOff.isEmpty {
            turns.append(ChatTurn(role: .user, content: """
            [Muster harness] Muster quit while you were running \(cutOff.joined(separator: "; ")). \
            It may have finished or half finished. Before doing it again, or anything after it that \
            changes files, runs a command or leaves the Mac, check where it stands with your tools, \
            and tell \(userName) if you cannot tell.
            """))
            changeConversations { $0.updateConversation(for: agentID) { $0.cutOff = nil } }
        }

        let project = agent.projectURL
        let check = project.flatMap { ProjectCheck.command(in: $0) }
        let kind: UsageKind = depth > 0 ? .handoff
            : conversations.conversation(for: agentID).messages.last(where: { $0.role == .user })?.routineID != nil ? .routine : .chat
        let budget = project == nil ? Self.chatRounds : Self.projectRounds
        let automaticContinuations = kind == .routine ? 0 : Self.automaticContinuationCount
        let maximumRounds = budget * (1 + automaticContinuations)
        let automaticSteps = maximumRounds - budget
        var written = ""
        var round = 0
        var retries = 0
        var freeModelRepairs = 0
        var compacted = false
        var repeats = RepeatTracker()
        var touched = false
        var verified = false
        var nudged = false
        var fixes = ContextFixes()
        var activeConfig = config
        var brainProviderID = config.id
        while round < maximumRounds {
            // What the person wrote while the last step ran joins this one.
            if depth == 0, let waiting = steering.removeValue(forKey: agentID), !waiting.isEmpty {
                var added = waiting.map { message -> ChatTurn in
                    var turn = ChatTurn(role: .user, content: message.contentWithContext)
                    turn.pictures = message.pictures
                    return turn
                }
                showPictures(in: &added, to: activeConfig)
                turns += added
            }
            // A background job that ended since the last step says so without being asked.
            if let ended = jobNotices.removeValue(forKey: agentID) {
                turns += ended.map { ChatTurn(role: .user, content: "[Muster harness] \($0)") }
            }
            // Make room before the provider would refuse, not after (ADR 0039).
            if let refusal = fitContext(&turns, tools: tools, model: brainModel, agentID: agentID, fixes: &fixes) {
                let notice = ChatMessage(role: .assistant, content: "", isError: true)
                append(notice, to: agentID)
                fail(notice.id, agentID, refusal)
                save()
                return written
            }
            let reply = ChatMessage(role: .assistant, content: "")
            // The words gather in the reply's own `LiveText` while they stream, watched by its bubble
            // alone; the conversation takes them once the step's stream is done (ADR 0037).
            let live = LiveText()
            liveTexts[reply.id] = live
            append(reply, to: agentID)
            var calls: [ToolCall] = []
            var pending = ""
            func flushPending() {
                guard !pending.isEmpty else { return }
                live.text += pending
                pending = ""
            }
            /// Hands the streamed words to the conversation: when the stream is done, or the moment
            /// it fails or stops, before anything reads the reply. A model that writes a tool call
            /// as text leaves markup no one can run, so it is taken out here, as a room does.
            func settleLive() {
                flushPending()
                guard liveTexts.removeValue(forKey: reply.id) != nil, !live.text.isEmpty else { return }
                guard ToolMarkup.containsMarkup(live.text) else {
                    // Ordinary words keep their exact text, trailing space and all.
                    appendText(live.text, to: reply.id, agentID)
                    return
                }
                let text = ToolMarkup.strip(live.text)
                if !text.isEmpty {
                    appendText(text, to: reply.id, agentID)
                } else if access == .none {
                    // It wrote only a call it cannot make: say what happened, not nothing.
                    appendText(Self.noToolsAnswer, to: reply.id, agentID)
                }
            }
            let makeup = PromptMakeup.measure(turns: turns, tools: tools)
            let brainSpan = timelines.open(
                .brain, in: timelineID, agentID: agentID, depth: depth,
                title: ModelName.display(brainModel), detail: brainName, at: clock()
            )
            do {
                for try await event in Coalesced.stream(client.stream(
                    model: brainModel, turns: turns, tools: tools,
                    // The person's choice is for its own brain; a backup answers as it always does.
                    effort: !onBackup && config.takesReasoningEffort ? agent.reasoningEffort : .automatic
                )) {
                    switch event {
                    case .text, .toolCall, .localTool, .thinking: timelines.firstWord(brainSpan, in: timelineID, at: clock())
                    case .planUsage, .usage: break
                    }
                    switch event {
                    case let .text(delta):
                        if let started = thinking[reply.id] {
                            thinking[reply.id] = nil
                            updateMessage(reply.id, in: agentID) { $0.thoughtFor = self.clock().timeIntervalSince(started) }
                        }
                        // Already gathered by `Coalesced`: paint it now.
                        pending += delta
                        flushPending()
                    case let .toolCall(call): calls.append(call)
                    case let .localTool(name, detail):
                        let step = Self.localBrainActivity(name: name, detail: detail)
                        let card = ChatMessage(role: .assistant, content: "", createdAt: clock(), activity: step)
                        insertBefore(reply.id, message: card, in: agentID)
                        let span = timelines.open(
                            .tool, in: timelineID, agentID: agentID, depth: depth,
                            title: name, detail: detail, at: clock()
                        )
                        timelines.close(span, in: timelineID, at: clock())
                    case let .thinking(said):
                        if thinking[reply.id] == nil { thinking[reply.id] = clock() }
                        if !said.isEmpty { updateMessage(reply.id, in: agentID) { $0.reasoning = ($0.reasoning ?? "") + said } }
                    case let .planUsage(used, resets, weekly, weeklyResets):
                        planUsage[brainProviderID] = PlanUsage(
                            used: used, resetsAt: resets, seenAt: clock(), weekly: weekly, weeklyResetsAt: weeklyResets
                        )
                    case let .usage(count):
                        if count.input > 0 { contextAnchor[agentID] = (count.input, makeup.sum) }
                        recordUsage(count, makeup: makeup, agentID: agentID, providerID: brainProviderID, model: brainModel, kind: kind)
                        timelines.count(count, for: brainSpan, in: timelineID)
                    }
                }
                settleLive()
                thinking[reply.id] = nil
                timelines.close(brainSpan, in: timelineID, at: clock())
            } catch is CancellationError {
                settleLive()
                thinking[reply.id] = nil
                return written
            } catch {
                settleLive()
                thinking[reply.id] = nil
                if Task.isCancelled { return written }
                timelines.close(brainSpan, in: timelineID, at: clock(), failed: true)
                let problem = ProviderProblem(error)
                diagnostics.record(.provider, "\(brainName) · \(brainModel): \(redactedSecrets(error.localizedDescription))", at: clock())
                // Only a call that produced nothing can be repeated without the person noticing.
                let untouched = (message(reply.id, in: agentID)?.content ?? "").isEmpty && calls.isEmpty
                if untouched, activeConfig.id == LocalBrain.openCode.providerID,
                   LocalBrain.isOpenCodeFreeSelection(brainModel), freeModelRepairs < 2,
                   let repair = LocalBrain.deprecatedOpenCodeFreeModels(in: error.localizedDescription),
                   repair.replacement != brainModel {
                    freeModelRepairs += 1
                    // Trust OpenCode's explicit free replacement and save it, so the next turn
                    // does not spend a retry on the same deprecated catalog entry.
                    repairOpenCodeFreeModel(repair.expired)
                    removeIfEmpty(reply.id, in: agentID)
                    brainModel = repair.replacement
                    client = self.client(for: activeConfig)
                    continue
                }
                if untouched, problem.isPassing, retries < Self.retryDelays.count {
                    removeIfEmpty(reply.id, in: agentID)
                    try? await pause(Self.retryDelays[retries])
                    retries += 1
                    if Task.isCancelled { return written }
                    continue
                }
                if untouched, problem == .contextTooLong, !compacted {
                    compacted = true
                    contextAnchor[agentID] = nil
                    removeIfEmpty(reply.id, in: agentID)
                    turns = Self.compacted(turns)
                    // The digest can drop the plan card; the standing line is what keeps the shape.
                    if !turns.contains(where: { $0.content?.contains("[My plan:") == true }),
                       let plan = Plan.latest(in: conversations.conversation(for: agentID).messages) {
                        turns.append(ChatTurn(role: .user, content: "[Muster harness] \(plan.standing)"))
                    }
                    continue
                }
                // Its own brain is out for good: the backup answers, and says so in one line.
                if untouched, !onBackup, let backup = backupBrain(for: agent) {
                    onBackup = true
                    contextAnchor[agentID] = nil
                    removeIfEmpty(reply.id, in: agentID)
                    let reason = problem.message(provider: brainName, model: ModelName.display(brainModel), detail: error.localizedDescription)
                    var backupModel = backup.model
                    if backup.config.id == LocalBrain.openCode.providerID, LocalBrain.isOpenCodeFreeSelection(backupModel),
                       let resolved = await resolveOpenCodeModel(for: backup.config, selected: backupModel, updating: nil) {
                        backupModel = resolved
                    }
                    activeConfig = backup.config
                    client = self.client(for: backup.config)
                    brainProviderID = backup.config.id
                    brainModel = backupModel
                    brainName = backup.config.name
                    if !backup.config.seesPictures {
                        for index in turns.indices where !turns[index].images.isEmpty {
                            turns[index].images = []
                        }
                    }
                    addCard(Activity(
                        kind: .backup, subject: "\(ModelName.display(backupModel)) (\(backup.config.name))",
                        reason: reason, status: .done
                    ), to: agentID)
                    continue
                }
                fail(reply.id, agentID, problem.message(
                    provider: brainName, model: ModelName.display(brainModel), detail: error.localizedDescription
                ))
                return written
            }
            flushPending()
            round += 1

            let text = message(reply.id, in: agentID)?.content ?? ""
            written += text
            noticeMention(text, by: agent, roomID: nil)
            removeIfEmpty(reply.id, in: agentID)
            if Task.isCancelled { return written }
            if calls.isEmpty {
                // A coding turn that changed files without checking gets one nudge: "done" without
                // evidence is the failure this harness exists to stop.
                if !nudged, let check, touched, !verified, round < budget {
                    nudged = true
                    turns.append(ChatTurn(role: .user, content: """
                    [Muster harness] You changed files and have not run the project check since. Run \
                    `\(check)` now, or say exactly what you could not verify.
                    """))
                    continue
                }
                return written
            }

            turns.append(ChatTurn(role: .assistant, content: text.isEmpty ? nil : text, toolCalls: calls))
            let results = await runTools(
                calls, from: agent, depth: depth, connectors: connectorToolset.mapping,
                knownTools: knownTools, parallelReads: Set(tools.lazy.filter(\.mayRunInParallel).map(\.name))
            )
            // What tool_search loaded is offered from the next step on.
            let nowLoaded = Set(conversations.conversation(for: agentID).loadedTools ?? [])
            if nowLoaded != loaded {
                loaded = nowLoaded
                tools = offered()
                knownTools = Set(tools.map(\.name))
                // The list of tools still to load shrinks with them.
                let shorter = ToolCatalog.advertisement(deferred.filter { !loaded.contains($0.name) })
                if !advertised.isEmpty, let content = turns.first?.content, content.contains(advertised) {
                    turns[0].content = content.replacingOccurrences(of: "\n\n" + advertised, with: shorter.isEmpty ? "" : "\n\n" + shorter)
                }
                advertised = shorter
            }
            var reminders: [String] = []
            for (call, result) in zip(calls, results) {
                switch call.name {
                case "write_file", "edit_file":
                    touched = true
                    verified = false
                case "run_command":
                    // A command only counts as verification when it is the project's own check;
                    // `ls` or `git status` after an edit should not silence the nudge.
                    if let check, !result.hasPrefix("\(userName) said no"),
                       Self.runsCheck(call, check: check) {
                        verified = true
                    }
                default:
                    break
                }
                if let reminder = repeats.reminder(for: call) { reminders.append(reminder) }
                // A saved output is already the model's chosen slice; shortening it again would
                // spill the spill.
                let shown = call.name == "read_output"
                    ? result
                    : ToolOutput.bounded(result, tool: call.name, spill: spillStore(for: agent.id))
                turns.append(.toolResult(for: call, shown))
            }
            for reminder in reminders {
                turns.append(ChatTurn(role: .user, content: "[Muster harness] \(reminder)"))
            }
            if Task.isCancelled { return written }
            if round == budget, automaticSteps > 0 {
                turns.append(ChatTurn(role: .user, content: """
                [Muster harness] The usual \(budget)-step budget is reached. Continue this same request \
                automatically for up to \(budget) more steps. Focus on finishing the requested work; do \
                not begin unrelated tasks. If the work is already complete, give the final summary now.
                """))
            } else {
                let left = round < budget ? budget - round : maximumRounds - round
                if left > 0, left <= Self.wrapUpRounds {
                    let step = left == 1 ? "one step" : "\(left) steps"
                    let progress = round < budget
                        ? "Step \(round) of \(budget)"
                        : "Automatic continuation step \(round - budget) of \(budget)"
                    turns.append(ChatTurn(role: .user, content: """
                    [Muster harness] \(progress): \(step) left in this answer. Wrap up \
                    what you are doing; if you cannot finish, say what is done and what is blocked.
                    """))
                }
            }
        }
        // One automatic continuation is included. Beyond that hard cap, make the incomplete work
        // visible and let the person decide whether another bounded run is worth the cost.
        let stoppedContent = automaticSteps > 0
            ? "I continued once automatically and reached the total step limit. Ask me to continue and I'll pick up where I left off."
            : "I reached this turn's step limit. Ask me to continue and I'll pick up where I left off."
        let continueQuestion = automaticSteps > 0
            ? "I used both step budgets. Continue where I left off?"
            : "I reached this turn's step limit. Continue where I left off?"
        var stopped = ChatMessage(
            role: .assistant,
            content: stoppedContent
        )
        if depth == 0 {
            stopped.choice = Choice(
                question: continueQuestion,
                options: ["Continue"]
            )
        }
        append(stopped, to: agentID)
        save()
        // A handoff answer must not read as complete when the teammate ran out of steps.
        return written + "\n\n" + Self.stepLimitNote(agent.name)
    }

    /// Inserts an activity line immediately before the live streaming reply bubble so local CLI
    /// tool actions stack cleanly above the teammate's answer.
    private func insertBefore(_ messageID: UUID, message: ChatMessage, in agentID: UUID) {
        changeConversations { state in
            state.updateConversation(for: agentID) { conversation in
                if let index = Conversation.messageIndex(messageID, in: conversation.messages) {
                    conversation.messages.insert(message, at: index)
                } else {
                    conversation.messages.append(message)
                }
            }
        }
    }

    /// Maps a local coding CLI tool event (Claude Code, Codex, OpenCode) to a quiet native Activity.
    static func localBrainActivity(name: String, detail: String) -> Activity {
        let lower = name.lowercased()
        let subject = detail.isEmpty ? name : detail
        if lower.contains("read") || lower == "view" {
            return Activity(kind: .read, subject: subject, status: .done)
        }
        if lower.contains("edit") || lower.contains("patch") || lower.contains("replace") {
            return Activity(kind: .edit, subject: subject, status: .done)
        }
        if lower.contains("write") || lower.contains("create") {
            return Activity(kind: .write, subject: subject, status: .done)
        }
        if lower.contains("grep") || lower.contains("search") {
            return Activity(kind: .search, subject: subject, status: .done)
        }
        if lower.contains("glob") || lower.contains("list") || lower == "ls" || lower.contains("find") {
            return Activity(kind: .list, subject: subject, status: .done)
        }
        if lower.contains("web") || lower.contains("fetch") {
            return Activity(kind: .web, subject: subject, status: .done)
        }
        return Activity(kind: .command, subject: subject, status: .done)
    }

    /// Resolves OpenCode's `opencode/auto-free` sentinel (or retired free model) to a live free model.
    func resolveOpenCodeModel(for config: ProviderConfig, selected: String, updating agent: Agent?) async -> String? {
        await loadModels(for: config.id)
        let freeModels = offeredModels[config.id] ?? []
        guard let current = LocalBrain.resolvedOpenCodeFreeModel(selected: selected, available: freeModels) else {
            return nil
        }
        if let agent, agent.model != LocalBrain.openCodeAutoFreeModel, current != agent.model {
            var changed = agent
            changed.model = LocalBrain.openCodeAutoFreeModel
            updateAgent(changed)
        }
        return current
    }

    private func appendText(_ delta: String, to id: UUID, _ agentID: UUID) {
        updateMessage(id, in: agentID) { $0.content += delta }
    }

    private func removeIfEmpty(_ id: UUID, in agentID: UUID) {
        state.updateConversation(for: agentID) { conversation in
            conversation.messages.removeAll { $0.id == id && $0.isBlank }
        }
    }

    private func fail(_ messageID: UUID, _ agentID: UUID, _ text: String) {
        updateMessage(messageID, in: agentID) { message in
            if message.content.isEmpty {
                message.content = text
                message.isError = true
            }
        }
        if message(messageID, in: agentID)?.isError == false {
            append(ChatMessage(role: .assistant, content: text, isError: true), to: agentID)
        }
    }

}
