import Foundation

/// Rooms: who takes the floor, a teammate's turn, and work taken on from the room (ADR 0005).
extension AppModel {
    // MARK: Rooms

    /// Teammate turns per message from the person, so a room cannot talk forever.
    public static let maxRoomTurns = 8
    /// How often one teammate may speak in a row of turns.
    public static let maxTurnsPerTeammate = 3
    /// Read-only code inspection rounds a teammate may take during one room turn.
    static let maxRoomToolRounds = 6
    private static let roomCodeToolNames: Set<String> = [
        "list_files", "find_files", "read_file", "search_files", "read_git",
    ]

    public var rooms: [Room] { roomsOnly }

    public func room(_ id: UUID?) -> Room? {
        roomsOnly.first { $0.id == id }
    }

    public func isBusy(room id: UUID) -> Bool {
        busyRoomIDs.contains(id)
    }

    public func waitForRoom(_ id: UUID) async {
        await roomRuns[id]?.value
    }

    @discardableResult
    public func addRoom(name: String = "New room", memberIDs: [UUID], project: String? = nil) -> Room {
        let room = Room(name: name, memberIDs: memberIDs, project: project)
        state.rooms.append(room)
        selectedRoomID = room.id
        save()
        return room
    }

    public func updateRoom(_ room: Room) {
        guard let index = roomsOnly.firstIndex(where: { $0.id == room.id }) else { return }
        // Edits from the sheet never overwrite messages that arrived while it was open.
        state.rooms[index].name = room.name
        state.rooms[index].memberIDs = room.memberIDs
        state.rooms[index].project = room.project
        save()
    }

    /// Points a room at a shared project folder (e.g. a git repo), or clears it with nil.
    public func setRoomProject(_ folder: URL?, for roomID: UUID) {
        updateRoom(roomID) {
            $0.project = folder?.resolvingSymlinksInPath().standardizedFileURL.path
        }
        save()
    }

    /// Providers ready to run Muster's harness immediately, used to distribute multi-model crews.
    private func readyBrainPool() -> [ProviderConfig] {
        let ready = rest.providers.filter { config in
            if config.id == ChatGPTPlan.providerID { return isChatGPTSignedIn }
            if LocalBrain(providerID: config.id) != nil { return false }
            return !config.requiresKey || !apiKey(for: config.id).isEmpty
        }
        let fallback = rest.agents.first.flatMap { provider($0.providerID) } ?? rest.providers[0]
        return ready.isEmpty ? [fallback] : ready
    }

    /// Creates a ready-to-use multi-model Code Review Room with three complementary teammates
    /// (Architect, Reviewer, Security & Perf), spread across available configured brains when
    /// multiple providers are ready, and selects the new room.
    @discardableResult
    public func createCodeReviewCrew(project: URL? = nil) -> Room {
        let pool = readyBrainPool()

        let specs: [(name: String, role: String, instructions: String, tint: Tint, look: Look)] = [
            (
                "Architect",
                "Design & modularity",
                "Review architecture, boundaries, API clarity, and long-term maintainability. Cite exact file paths and line numbers.",
                .sky,
                .bloom
            ),
            (
                "Reviewer",
                "Correctness & edge cases",
                "Hunt for logic bugs, race conditions, missing error handling, and test gaps in diffs. Keep comments concrete and concise.",
                .sage,
                .pebble
            ),
            (
                "Security",
                "Security & performance",
                "Audit inputs, auth, secret handling, sandboxing, and hot-path performance bottlenecks. Cite exact lines and concrete fixes.",
                .coral,
                .star
            ),
        ]

        let projectPath = project?.resolvingSymlinksInPath().standardizedFileURL.path
        var memberIDs: [UUID] = []
        for (index, spec) in specs.enumerated() {
            let chosen = pool[index % pool.count]
            let agent = Agent(
                name: spec.name,
                role: spec.role,
                instructions: spec.instructions,
                providerID: chosen.id,
                model: chosen.defaultModel,
                tint: spec.tint,
                look: spec.look,
                project: projectPath
            )
            state.agents.append(agent)
            memberIDs.append(agent.id)
        }
        let roomName = project.map { "\($0.lastPathComponent) Review" } ?? "Code Review"
        return addRoom(name: roomName, memberIDs: memberIDs, project: projectPath)
    }

    /// Creates a multi-teammate crew and shared Room from a `CrewTemplate`, spreading teammates
    /// across ready configured brains, wiring available connectors, and attaching starter skills.
    @discardableResult
    public func addCrew(from template: CrewTemplate, project: URL? = nil) -> Room {
        if template.id == "code-review" {
            return createCodeReviewCrew(project: project)
        }
        return addCustomCrew(name: template.roomName, templateIDs: template.teammateIDs, project: project)
    }

    /// Creates a custom crew of teammates from any combination of `TeammateCatalog` IDs and opens
    /// a shared Room containing all of them.
    @discardableResult
    public func addCustomCrew(name: String, templateIDs: [String], project: URL? = nil) -> Room {
        let pool = readyBrainPool()
        let projectPath = project?.resolvingSymlinksInPath().standardizedFileURL.path

        var memberIDs: [UUID] = []
        var seen = Set<String>()
        for (index, id) in templateIDs.enumerated() where seen.insert(id).inserted {
            guard let teammate = TeammateCatalog.template(id: id) else { continue }
            let chosen = pool[index % pool.count]
            let connectors = teammate.connectors.compactMap { connectorID in
                rest.connectors.first { $0.templateID == connectorID }.map { AgentConnector(connectorID: $0.id) }
            }
            let skills = ensureStarterSkills(teammate.skills)
            let agent = Agent(
                name: teammate.name,
                role: teammate.role,
                instructions: teammate.instructions,
                providerID: chosen.id,
                model: chosen.defaultModel,
                tint: teammate.tint,
                look: teammate.look,
                connectors: connectors,
                skills: skills,
                project: projectPath
            )
            state.agents.append(agent)
            memberIDs.append(agent.id)
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let roomName = trimmed.isEmpty ? "Custom Crew" : trimmed
        return addRoom(name: roomName, memberIDs: memberIDs, project: projectPath)
    }

    public func deleteRoom(_ id: UUID) {
        stopRoom(id)
        drafts[id] = nil
        composerSelections[.room(id)] = nil
        state.rooms.removeAll { $0.id == id }
        state.memories.removeAll { $0.roomID == id }
        unfile(id)
        if selectedRoomID == id { selectedAgentID = rest.agents.first?.id }
        save()
    }

    public func clearRoom(_ id: UUID) {
        stopRoom(id)
        self[composer: .room(id)].replyID = nil
        updateRoom(id) { $0.messages.removeAll() }
        save()
    }

    /// Locally summarises earlier room messages (0 LLM tokens) so future room turns start lean
    /// while keeping all messages visible on screen and all room/crew memories intact.
    public func compactRoom(_ id: UUID) {
        guard !isBusy(room: id), let room = room(id) else { return }
        let since = room.messages.lastIndex { $0.contextNote?.kind == .rewritten }.map { $0 + 1 } ?? 0
        let slice = room.messages[since...].filter {
            !$0.isError && $0.contextNote == nil && $0.activity == nil
                && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !slice.isEmpty else { return }
        let previous = since > 0 ? room.messages[since - 1].contextNote?.summary : nil
        let turns = slice.map { message -> ChatTurn in
            if let author = message.author {
                let speaker = self.agent(author)?.name ?? "Teammate"
                return ChatTurn(role: .assistant, content: "\(speaker): \(message.content)")
            }
            return ChatTurn(role: .user, content: "\(userName): \(message.contentWithContext)")
        }
        var summary = Compaction.summary(of: turns, plan: nil, jobs: [])
        if let previous, !previous.isEmpty {
            summary = "Before that:\n" + Retention.headTail(previous, limit: Compaction.digestLimit) + "\n\n" + summary
        }
        updateRoom(id) {
            $0.messages.append(ChatMessage(
                role: .assistant, content: "", createdAt: clock(),
                contextNote: ContextNote(kind: .rewritten, count: slice.count, summary: summary)
            ))
        }
        save()
    }

    public func stopRoom(_ id: UUID) {
        roomRuns[id]?.cancel()
    }

    /// @mentions address named teammates; an explicit call to everyone queues the whole room;
    /// otherwise a reply targets its author and an unaddressed message goes to the host.
    public func post(_ text: String, to roomID: UUID, references: [Reference] = [], replyingTo: UUID? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let files = references.filter { if case .file = $0 { true } else { false } }
        guard !text.isEmpty || !files.isEmpty, !isBusy(room: roomID), let room = room(roomID) else { return }

        let priorMessages = room.messages
        let answered = replyingTo.flatMap { id in priorMessages.first { $0.id == id } }
        var message = ChatMessage(role: .user, content: text, createdAt: clock(), context: context(for: references, from: nil))
        message.attachments = files.isEmpty ? nil : files
        message.replyTo = answered.map { quote($0, speaker: nil) }
        updateRoom(roomID) { $0.messages.append(message) }
        let prRef = GitHubPR.firstReference(in: text)
        let routing = roomAddressedIDs(for: message, in: room, priorMessages: priorMessages)
        let queue = routing.ids

        busyRoomIDs.insert(roomID)
        let messageID = message.id
        roomRuns[roomID] = Task { [weak self] in
            guard let self else { return }
            if let prRef {
                self.roomActivity[roomID] = "Loading \(prRef.slug) from GitHub…"
                let extra: String
                do {
                    let summary = try await self.fetchGitHubPR(prRef)
                    extra = summary.formattedContext
                } catch {
                    extra = "[Muster harness] Could not load GitHub PR \(prRef.slug) automatically: \(error.localizedDescription)"
                }
                self.roomActivity[roomID] = nil
                if !Task.isCancelled {
                    self.updateRoomMessage(messageID, in: roomID) { msg in
                        msg.context = msg.context.map { $0 + "\n\n" + extra } ?? extra
                    }
                }
            }
            if !Task.isCancelled {
                await self.runRoom(roomID, queue: queue)
            }
            self.finishRoom(roomID)
        }
    }

    /// Loads a GitHub Pull Request (by URL, `owner/repo#123`, or `#123` for the room's repo) and
    /// launches a parallel multi-model review across every teammate in `roomID`.
    public func reviewGitHubPR(_ input: String, focus: String? = nil, in roomID: UUID) async throws {
        guard !isBusy(room: roomID), let room = room(roomID) else { return }
        let defaultRepo: (owner: String, repo: String)?
        if let project = room.projectURL {
            defaultRepo = await GitHubPR.remoteRepository(in: project)
        } else {
            defaultRepo = nil
        }
        guard let ref = GitHubPR.parse(input, defaultRepo: defaultRepo) else {
            throw GitHubPR.FetchError.invalidReference(input)
        }
        let summary = try await fetchGitHubPR(ref)
        guard !isBusy(room: roomID), let currentRoom = self.room(roomID) else { return }

        let trimmedFocus = focus?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var prompt = "Everyone: review GitHub PR \(summary.headline)\n\(ref.url.absoluteString)"
        if !trimmedFocus.isEmpty {
            prompt += "\nFocus: \(trimmedFocus)"
        }
        let message = ChatMessage(
            role: .user,
            content: prompt,
            createdAt: clock(),
            context: summary.formattedContext
        )
        updateRoom(roomID) { $0.messages.append(message) }
        let queue = currentRoom.memberIDs.compactMap { agent($0)?.id }
        guard !queue.isEmpty else { return }
        busyRoomIDs.insert(roomID)
        roomRuns[roomID] = Task { [weak self] in
            await self?.runRoom(roomID, queue: queue)
            self?.finishRoom(roomID)
        }
    }

    /// True once at least two distinct teammates have spoken in `roomID`, making synthesis useful.
    public func canSynthesizeRoom(_ roomID: UUID) -> Bool {
        guard let room = room(roomID) else { return false }
        let speakers = Set(room.messages.compactMap { $0.isError ? nil : $0.author })
        return speakers.count >= 2
    }

    /// Asks the room's host to consolidate the multi-model discussion into agreements,
    /// disagreements, and a prioritized, actionable fix checklist.
    public func synthesizeRoom(_ roomID: UUID) {
        guard !isBusy(room: roomID), let room = room(roomID), let hostID = room.hostID,
              let host = agent(hostID) else { return }
        let prompt = "@\(host.name) Synthesize what the room found: 1) Agreements, 2) Disagreements, and 3) a prioritized fix checklist with exact files and lines. Keep it crisp and actionable."
        post(prompt, to: roomID)
    }

    /// Hands the latest room review / synthesis straight to one teammate's own chat so it can apply
    /// the agreed fixes with its full coding harness, switching the window to that teammate.
    public func handOffRoomFixes(_ roomID: UUID, to targetID: UUID) {
        guard let room = room(roomID), let target = agent(targetID) else { return }
        guard target.destination.isLocal else {
            updateRoom(roomID) {
                $0.messages.append(ChatMessage(role: .assistant, content: Self.roomAway(target), createdAt: clock(), isError: true, author: targetID))
            }
            save()
            return
        }
        // Attach the room's shared repo if the teammate doesn't have a project folder yet.
        if target.project == nil, let project = room.projectURL {
            setProject(project, for: targetID)
        }
        let recent = room.messages
            .filter { !$0.isError && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .suffix(8)
        let transcript = recent.map { message -> String in
            let speaker = message.author.flatMap { agent($0)?.name } ?? userName
            return "\(speaker): \(message.content)"
        }.joined(separator: "\n\n")
        let bounded = transcript.count > 12_000 ? String(transcript.suffix(12_000)) : transcript

        workingFor[targetID] = room.id
        var message = ChatMessage(
            role: .user,
            content: "Apply the agreed fixes from \(room.name) and run the project checks.",
            createdAt: clock()
        )
        message.context = """
        [Muster harness] \(userName) handed the fixes from the room "\(room.name)" to you. \
        Read the relevant files first, apply the concrete fixes cleanly, run the project's build/test \
        check, and post a short summary back in "\(room.name)" with post_in_room when verified.

        Recent discussion from \(room.name):
        \(bounded)
        """
        state.updateConversation(for: targetID) { $0.messages.append(message) }
        selectedAgentID = targetID
        if isStreaming(targetID) {
            steering[targetID, default: []].append(message)
            save()
            return
        }
        streamingAgentIDs.insert(targetID)
        runs[targetID] = Task { [weak self] in
            repeat {
                _ = await self?.respond(targetID, depth: 0)
            } while !Task.isCancelled && !(self?.steering[targetID]?.isEmpty ?? true)
            self?.finish(targetID)
        }
        save()
    }

    /// The turns one message sets off. Everyone who is due speaks at once, on the same view of the
    /// room, as people in a room do; whoever they name makes up the next round (ADR 0005). `caller`
    /// is the teammate whose post named the first ones, if it was not the person.
    func runRoom(_ roomID: UUID, queue initial: [UUID], caller: UUID? = nil) async {
        var due = initial
        var callers: [UUID: [UUID]] = [:]
        if let caller { for id in initial { callers[id] = [caller] } }
        var turns = 0
        var spoken: [UUID: Int] = [:]

        while !Task.isCancelled {
            // Named by a post that came while the room was talking: they join this round.
            for invite in roomInvites.removeValue(forKey: roomID) ?? [] {
                if !due.contains(invite.guest) { due.append(invite.guest) }
                callers[invite.guest, default: []].append(invite.caller)
            }
            guard turns < Self.maxRoomTurns, let room = room(roomID) else { return }
            let round = Array(due.filter {
                room.memberIDs.contains($0) && spoken[$0, default: 0] < Self.maxTurnsPerTeammate
            }.prefix(Self.maxRoomTurns - turns))
            guard !round.isEmpty else { return }
            let called = callers
            due = []
            callers = [:]
            roomSpeakers[roomID] = round.first

            let answers = await speakTogether(round, in: room, calledBy: called)
            for (speakerID, said) in answers {
                turns += 1
                spoken[speakerID, default: 0] += 1
                let others = room.memberIDs.filter { $0 != speakerID }.compactMap { agent($0) }
                for next in Self.mentions(in: said, among: others) {
                    if !due.contains(next) { due.append(next) }
                    callers[next, default: []].append(speakerID)
                }
            }
        }
    }

    /// One round: each line is on screen, with its typing dots, before anyone's first word.
    private func speakTogether(_ round: [UUID], in room: Room, calledBy callers: [UUID: [UUID]]) async -> [(UUID, String)] {
        if round.count == 1, let only = round.first {
            return [(only, await speak(only, in: room.id, calledBy: callers[only] ?? []))]
        }
        let entries = round.map { speakerID in
            let line = ChatMessage(role: .assistant, content: "", author: speakerID)
            updateRoom(room.id) { $0.messages.append(line) }
            roomActiveLines[room.id, default: []].insert(line.id)
            roomWriters[room.id, default: []].append(speakerID)
            return (agentID: speakerID, lineID: line.id)
        }
        let tasks = entries.map { entry in
            (entry.agentID, Task { @MainActor in
                await self.speak(entry.agentID, in: room.id, existingLineID: entry.lineID, snapshot: room,
                                 calledBy: callers[entry.agentID] ?? [])
            })
        }
        var answers: [(UUID, String)] = []
        await withTaskCancellationHandler {
            for (agentID, task) in tasks { answers.append((agentID, await task.value)) }
        } onCancel: {
            for (_, task) in tasks { task.cancel() }
        }
        return answers
    }

    /// One teammate takes the floor: streams its message into the room and returns it.
    func speak(_ agentID: UUID, in roomID: UUID, existingLineID: UUID? = nil, snapshot: Room? = nil, calledBy callers: [UUID] = []) async -> String {
        guard let agent = agent(agentID), let room = snapshot ?? room(roomID) else { return "" }
        let lineID: UUID
        if let existingLineID {
            lineID = existingLineID
        } else {
            let line = ChatMessage(role: .assistant, content: "", author: agentID)
            lineID = line.id
            updateRoom(roomID) { $0.messages.append(line) }
        }
        roomActiveLines[roomID, default: []].insert(lineID)
        if roomWriters[roomID]?.contains(agentID) != true { roomWriters[roomID, default: []].append(agentID) }
        defer {
            roomActiveLines[roomID]?.remove(lineID)
            roomWriters[roomID]?.removeAll { $0 == agentID }
            roomLineActivity[lineID] = nil
        }
        // A room shares this Mac's project and passes the floor to teammates that act here.
        guard agent.destination.isLocal else {
            updateRoomMessage(lineID, in: roomID) {
                $0.content = Self.roomAway(agent)
                $0.isError = true
            }
            return ""
        }
        // The line is on screen with its typing dots while a Keychain dialog, if any, is answered.
        await waitForKeys()
        if Task.isCancelled { return "" }

        guard let config = provider(agent.providerID), !needsKey(agent),
              config.id != ChatGPTPlan.providerID || rest.chatGPT?.isSignedIn == true
        else {
            let providerName = provider(agent.providerID)?.name ?? "provider"
            let missingPlan = provider(agent.providerID)?.id == ChatGPTPlan.providerID
            updateRoomMessage(lineID, in: roomID) {
                $0.content = missingPlan
                    ? "Sign in to your ChatGPT plan in Settings."
                    : "\(agent.name) needs your \(providerName) key. Add it in Settings (⌘,)."
                $0.isError = true
            }
            return ""
        }
        let client: any ChatProvider
        let ownToolsProject = room.projectURL ?? agent.projectURL
        if toolAccess(for: agent) == .own,
           let brain = LocalBrain(providerID: config.id), let project = ownToolsProject {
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
        var roomModel = agent.model
        if config.id == LocalBrain.openCode.providerID, LocalBrain.isOpenCodeFreeSelection(agent.model) {
            if let resolved = await resolveOpenCodeModel(for: config, selected: agent.model, updating: agent) {
                roomModel = resolved
            } else {
                updateRoomMessage(lineID, in: roomID) {
                    $0.content = "OpenCode did not list an active free model. Sign in to OpenCode and try again."
                    $0.isError = true
                }
                return ""
            }
        }
        var turns = roomTurns(for: agent, in: room, calledBy: callers)
        var pending = ""
        func flushPending() {
            guard !pending.isEmpty else { return }
            let text = pending
            pending = ""
            updateRoomMessage(lineID, in: roomID) { $0.content += text }
        }
        var work: [String] = []
        var spoken: String?
        var reactions: [String] = []
        var roomMemoryCalls: [ToolCall] = []
        // Gemini plan stops at each call and speaks after its result, where an API brain says its
        // words and its calls in one message. Without an answer to the call its words are lost.
        let waitsForEachCall = LocalBrain(providerID: config.id)?.takesMusterTools == true
        let roomProject = room.projectURL
        let codeTools: [ToolSpec] = (offersTools(to: agent) && roomProject != nil)
            ? Self.codeReadTools() + (roomProject.map(Git.isRepository) == true ? [Self.gitTool] : [])
            : []
        let roomTools = offersTools(to: agent)
            ? [Self.workOnItTool, Self.reactTool] + Self.memoryTools + Self.voiceTools + codeTools
            : []
        defer {
            roomActivity[roomID] = nil
            roomLineActivity[lineID] = nil
        }
        let roomWindow = contextWindow(roomModel)
        // A brain that only saved something or took work on has not answered yet: it hears its calls
        // went through and is asked, once, for the words.
        var askedForWords = false
        var roomMicrocompacted = false
        var roomCompacted = false
        do {
            var toolRound = 0
            while toolRound <= Self.maxRoomToolRounds {
                // Keep room prompts inside the model's context budget during multi-round code reads.
                let estimate = PromptMakeup.measure(turns: turns, tools: roomTools).sum
                switch ContextBudget.action(tokens: estimate, window: roomWindow, microcompacted: roomMicrocompacted, compacted: roomCompacted) {
                case .microcompact:
                    roomMicrocompacted = true
                    let (lighter, _) = Microcompaction.apply(turns)
                    turns = lighter
                case .compact:
                    roomCompacted = true
                    turns = Compaction.compact(turns)
                default:
                    break
                }
                var stepText = ""
                var codeCalls: [ToolCall] = []
                var notedCalls: [ToolCall] = []
                // A room redraws its whole thread for each piece, and several teammates may be
                // writing at once: fewer, bigger pieces than a private chat's.
                for try await event in Coalesced.stream(client.stream(
                    model: roomModel, turns: turns, tools: roomTools,
                    effort: config.takesReasoningEffort ? agent.reasoningEffort : .automatic
                ), every: .milliseconds(120)) {
                    if case let .localTool(name, detail) = event {
                        let label = Self.localBrainActivity(name: name, detail: detail).present
                        roomActivity[roomID] = label
                        roomLineActivity[lineID] = label
                    }
                    if case let .toolCall(call) = event, !roomTools.isEmpty {
                        if !Self.roomCodeToolNames.contains(call.name) { notedCalls.append(call) }
                        if Self.roomCodeToolNames.contains(call.name), roomProject != nil {
                            codeCalls.append(call)
                        } else if call.name == "remember" || call.name == "forget" {
                            // Asked again for its words, a brain may repeat the call with them.
                            if !roomMemoryCalls.contains(where: { $0.name == call.name && $0.arguments == call.arguments }) {
                                roomMemoryCalls.append(call)
                            }
                        } else if call.name == "voice_note" {
                            struct Arguments: Decodable { let text: String }
                            if let text = (try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)))?.text
                                .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                                spoken = VoiceNote.clip(text)
                            }
                        } else if call.name == Self.reactTool.name {
                            struct Arguments: Decodable { let emoji: String }
                            if let emoji = (try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)))?.emoji
                                .trimmingCharacters(in: .whitespacesAndNewlines), Reaction.isEmoji(emoji) {
                                reactions.append(emoji)
                            }
                        } else if call.name == Self.workOnItTool.name {
                            struct Arguments: Decodable { let task: String }
                            if let task = (try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)))?.task
                                .trimmingCharacters(in: .whitespacesAndNewlines), !task.isEmpty {
                                if !work.contains(task) { work.append(task) }
                            }
                        }
                    }
                    if case let .thinking(said) = event {
                        if thinking[lineID] == nil { thinking[lineID] = clock() }
                        if !said.isEmpty { updateRoomMessage(lineID, in: roomID) { $0.reasoning = ($0.reasoning ?? "") + said } }
                    }
                    if case let .usage(count) = event {
                        recordUsage(count, makeup: PromptMakeup.measure(turns: turns, tools: roomTools),
                                    agentID: agent.id, providerID: config.id, model: roomModel, kind: .room)
                    }
                    if case let .text(delta) = event {
                        if let started = thinking[lineID] {
                            thinking[lineID] = nil
                            updateRoomMessage(lineID, in: roomID) { $0.thoughtFor = self.clock().timeIntervalSince(started) }
                        }
                        stepText += delta
                        pending += delta
                        flushPending()
                    }
                }
                thinking[lineID] = nil
                flushPending()
                guard !Task.isCancelled, toolRound < Self.maxRoomToolRounds else { break }
                let silent = self.room(roomID)?.messages.first { $0.id == lineID }?.content
                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? false
                let owesWords = silent && !askedForWords
                    && notedCalls.contains { ["remember", "forget", Self.workOnItTool.name].contains($0.name) }
                    && !notedCalls.contains { $0.name == "voice_note" }
                if codeCalls.isEmpty, !notedCalls.isEmpty, waitsForEachCall || owesWords {
                    toolRound += 1
                    askedForWords = true
                    turns.append(ChatTurn(role: .assistant, content: stepText.isEmpty ? nil : stepText, toolCalls: notedCalls))
                    turns += notedCalls.map { .toolResult(for: $0, Self.roomCallNote($0.name)) }
                    continue
                }
                // Thought and wrote nothing at all, as reasoning models sometimes do: asked once more
                // before the person sees an error.
                if codeCalls.isEmpty, notedCalls.isEmpty, silent, !askedForWords, reactions.isEmpty, spoken == nil {
                    toolRound += 1
                    askedForWords = true
                    let ask = "[Muster harness] You finished without writing anything, so nobody saw a reply. Write it now, in a sentence or two."
                    if turns.last?.role == .user {
                        turns[turns.count - 1].content = (turns[turns.count - 1].content ?? "") + "\n\n" + ask
                    } else {
                        turns.append(ChatTurn(role: .user, content: ask))
                    }
                    continue
                }
                guard !codeCalls.isEmpty, let roomProject else { break }
                toolRound += 1
                turns.append(ChatTurn(role: .assistant, content: stepText.isEmpty ? nil : stepText, toolCalls: codeCalls))
                let label = Self.roomInspectionLabel(for: codeCalls)
                roomActivity[roomID] = label
                roomLineActivity[lineID] = label
                let results = await Self.runRoomCodeReads(codeCalls, in: roomProject)
                roomActivity[roomID] = nil
                roomLineActivity[lineID] = nil
                if Task.isCancelled { return "" }
                let spill = spillStore(for: agent.id)
                for (call, result) in zip(codeCalls, results) {
                    let bounded = ToolOutput.bounded(result, tool: call.name, spill: spill)
                    turns.append(.toolResult(for: call, bounded))
                }
                if toolRound == Self.maxRoomToolRounds {
                    turns.append(ChatTurn(role: .user, content: "[Muster harness] Give your concise reply to the room now based on what you read."))
                }
            }
        } catch {
            thinking[lineID] = nil
            roomActivity[roomID] = nil
            roomLineActivity[lineID] = nil
            flushPending()
            if Task.isCancelled { return "" }
            updateRoomMessage(lineID, in: roomID) { message in
                if message.content.isEmpty {
                    message.content = redactedSecrets(error.localizedDescription)
                    message.isError = true
                }
            }
        }
        flushPending()
        if Task.isCancelled { return "" }
        // A model that writes its commands as text instead of calling a tool leaves markup no one
        // can run; it is taken out, and a line that was nothing else says what it meant to do.
        updateRoomMessage(lineID, in: roomID) { message in
            guard !message.isError else { return }
            message.content = ToolMarkup.strip(message.content)
            if message.content.isEmpty, let first = work.first { message.content = "On it: \(first)" }
            message.tookOn = work.first
        }
        for task in work { takeOn(task, from: room, as: agent) }
        for call in roomMemoryCalls {
            if let activity = useRoomMemory(call, as: agent, in: roomID) {
                updateRoom(roomID) {
                    $0.messages.append(ChatMessage(
                        role: .assistant, content: "", createdAt: clock(), author: agent.id, activity: activity
                    ))
                }
            }
        }
        // A reaction lands on the person's latest line in the room, once per emoji.
        if let target = self.room(roomID)?.messages.last(where: { $0.role == .user && $0.author == nil }) {
            for emoji in Set(reactions) where target.reactions?.contains(Reaction(emoji: emoji, author: agent.id)) != true {
                updateRoomMessage(target.id, in: roomID) { $0.toggleReaction(emoji, author: agent.id) }
            }
        }
        // A voice note in a room: the line becomes the note, its words kept for everyone to read.
        if let spoken {
            let note = VoiceNote(text: spoken)
            updateRoomMessage(lineID, in: roomID) { message in
                guard !message.isError else { return }
                if message.content.isEmpty { message.content = spoken }
                message.voiceNote = note
            }
            stopSpeaking()
            await speak(note, messageID: lineID)
        }
        let said = self.room(roomID)?.messages.first { $0.id == lineID }
        // Never vanish silently if a model completed its turn with no words, no reaction, no
        // voice note and no work taken on: surface a clear error instead. A memory is no answer.
        if let said, !said.isError,
           said.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           reactions.isEmpty, spoken == nil, work.isEmpty {
            diagnostics.record(.provider, "\(agent.name) (\(ModelName.display(roomModel))) returned an empty reply in room \(room.name).", at: clock())
            updateRoomMessage(lineID, in: roomID) { message in
                message.content = "\(agent.name) returned an empty reply. Try again or switch model."
                message.isError = true
            }
            return ""
        }
        let words = said?.isError == false ? said?.content ?? "" : ""
        noticeMention(words, by: agent, roomID: roomID)
        return words
    }


    /// A room is for talking; the work happens in the teammate's own chat, with all its tools, and
    /// the result comes back to the room with post_in_room.
    private static let workOnItTool = ToolSpec(
        name: "work_on_it",
        description: "Do something that needs your tools (read code, run a command, use a connector) in your own chat. It starts after this message; when it is done, you post the result in this room.",
        parameters: .object([
            "type": .string("object"),
            "properties": .object([
                "task": .object(["type": .string("string"), "description": .string("What to find out or do, with the context you need.")]),
            ]),
            "required": .array([.string("task")]),
        ])
    )


    /// What a brain that waits for each call hears about one the room acts on after the message.
    private static func roomCallNote(_ name: String) -> String {
        switch name {
        case workOnItTool.name: "Taken on. It starts in your own chat after this message; now say in a few words that you are on it."
        case reactTool.name: "Reaction left. Add your reply if the message needs words."
        case "voice_note": "It will be spoken with this message."
        case "remember", "forget": "Saved. That is not an answer: now reply to the message in words."
        default: "There is no such tool in this room."
        }
    }

    /// A card in a teammate's own chat, for a room that shows it.
    public func shownCard(_ id: UUID, of agentID: UUID) -> ChatMessage? { message(id, in: agentID) }

    private func takeOn(_ task: String, from room: Room, as agent: Agent) {
        workingFor[agent.id] = room.id
        var message = ChatMessage(role: .user, content: "From \(room.name): \(task)", createdAt: clock())
        message.context = """
        [Muster harness] You took this on in the room "\(room.name)". Do it here with your tools, \
        then post what you found or did in "\(room.name)" with post_in_room, short, @mentioning \
        whoever needs it. A draft or anything waiting for \(userName) stays here in this chat: say \
        so in the room, so they know where to look.
        """
        // The brief can still say otherwise; the harness note is the last word on mail.
        if let mailboxNote { message.context! += " " + mailboxNote }
        state.updateConversation(for: agent.id) { $0.messages.append(message) }
        if isStreaming(agent.id) {
            steering[agent.id, default: []].append(message)
            save()
            return
        }
        streamingAgentIDs.insert(agent.id)
        runs[agent.id] = Task { [weak self] in
            repeat {
                _ = await self?.respond(agent.id, depth: 0)
            } while !Task.isCancelled && !(self?.steering[agent.id]?.isEmpty ?? true)
            self?.finish(agent.id)
        }
    }

    /// The room as one teammate reads it: its own lines as `assistant`, everyone else's as `user`
    /// with the speaker's name, merged so roles alternate (some providers insist).
    private func roomTurns(for agent: Agent, in room: Room, calledBy callers: [UUID] = []) -> [ChatTurn] {
        let members = room.memberIDs.filter { $0 != agent.id }.compactMap { self.agent($0) }
        var system: [String] = []
        if !agent.instructions.isEmpty { system.append(agent.instructions) }
        let role = agent.role.isEmpty ? "" : " (\(agent.role))"
        system.append("""
        You are \(agent.name)\(role), in the room "\(room.name)" with \(userName) and these teammates, \
        each on its own model:
        """)
        for member in members {
            let job = member.role.isEmpty ? "" : ": \(member.role)"
            system.append("- \(member.name)\(job) (\(ModelName.display(member.model)))")
        }
        system.append("""
        \(voiceGuide) In a room, one or two sentences is usually enough; do not repeat what a \
        teammate just said, and do not announce whose turn it is.
        Everyone sees the whole thread. Speak only for yourself and keep it short. To hand something \
        to a teammate here, @mention them by name (for example @\(members.first?.name ?? "Name")); \
        they speak next. Mention nobody when nothing needs them.
        Take the initiative within your job: when a request has a part that is yours, say what you \
        will do and start it, without waiting to be told twice. When a part is another teammate's \
        job, do not answer for them: @mention them with exactly what you need. When a decision needs \
        \(userName), say so plainly and stop.
        """)
        // The full-access local coding brain uses its own project tools; API-backed brains receive
        // Muster's fenced room tools and bridge longer work through work_on_it.
        let ownToolsHere = toolAccess(for: agent) == .own
        let toolsHere = offersTools(to: agent)
        let latestRequestIndex = room.messages.lastIndex(where: { $0.role == .user && $0.author == nil })
        let latestRequest = latestRequestIndex.map { room.messages[$0] }
        let priorMessages = latestRequestIndex.map { Array(room.messages[..<$0]) } ?? []
        let routing = latestRequest.map { roomAddressedIDs(for: $0, in: room, priorMessages: priorMessages) }
        let addressedIDs = routing?.ids ?? room.hostID.map { [$0] } ?? []
        let groupAddress = (routing?.parallel ?? false) && addressedIDs.contains(agent.id)
        let addressedNames = addressedIDs.compactMap { self.agent($0)?.name }
        let addressed = addressedNames.isEmpty ? "the room host" : addressedNames.joined(separator: ", ")
        // Keep per-turn addressing out of the system prompt so the room's prefix stays cache-warm across turns.
        // Crucially, `roomTurns` only runs for the teammate who ALREADY has the floor right now —
        // never tell the active speaker they aren't allowed to reply.
        let turnGuidance: String
        let callerNames = callers.compactMap { self.agent($0)?.name }.filter { $0 != agent.name }
        if !callerNames.isEmpty {
            // Even when the person's message was for it too: that one it has answered already.
            turnGuidance = """
            \(callerNames.joined(separator: " and ")) named you just now. Answer what they asked or gave \
            you, and only that; do not go back over \(userName)'s message. If it is settled, say so in one \
            line and name nobody.
            """
        } else if let waiting = routing?.waiting {
            turnGuidance = """
            \(userName)'s latest message only asks for an answer that never came. What waits for you is \
            their earlier message: "\(waiting.content.prefix(600))". Read what was said just before it, \
            which is what it is about, and answer it now, without apologising. \
            \(addressedIDs.count > 1 ? "The others answer at the same time: speak from your own job." : "")
            """
        } else if latestRequest.map({ RoomAddress.isNudge($0.content) }) ?? false {
            turnGuidance = """
            \(userName) is checking that you are there, and everything before was answered. Say in a \
            sentence or two where things stand and what comes next, or what you need from them.
            """
        } else if groupAddress {
            turnGuidance = """
            It is your turn to reply to \(userName)'s latest message, which is addressed to \
            \(addressedIDs.count == room.memberIDs.count ? "the whole room" : addressed + ", not to those who already answered"). \
            You all answer at the same time, without seeing each other's replies: speak from your own \
            job, about what was just said here, and leave the other parts to the others. Always answer \
            in words; if you agree and have nothing to add, say that in one line.
            """
        } else if addressedIDs.contains(agent.id) {
            turnGuidance = """
            It is your turn to reply to \(userName)'s latest message (addressed to \(addressed)). \
            Answer that current request directly; do not re-answer older requests from earlier in the thread. \
            If another teammate should take over next, @mention them by name.
            """
        } else {
            turnGuidance = """
            A teammate handed the floor to you in response to \(userName)'s latest message. \
            Answer their handoff concisely; @mention another teammate only if they need to speak next.
            """
        }
        system.append("""
        In this room, a reaction is an extra signal, not a substitute for your reply. Answer in words \
        when the latest message contains a question, request, idea, observation, or update that invites \
        discussion, even if you also react. Use a reaction alone only for a purely social message that \
        clearly needs no words, such as a thank-you, congratulations, or a joke. When unsure, reply.
        """)
        if ownToolsHere {
            system.append("""
            You have your own tools in your configured project, with the full access the person chose. \
            For code, commands, and files, use those tools directly in this turn. Do not call work_on_it; \
            that bridge is for other providers. Never leave the configured project unless the person's \
            request explicitly requires it.
            """)
        } else if toolsHere {
            if let roomProject = room.projectURL {
                let gitNote = Git.isRepository(roomProject)
                    ? " and read_git (status, diff with optional ref like main...HEAD, log, show, branches)"
                    : ""
                system.append("""
                This room is attached to the project "\(roomProject.lastPathComponent)". You can \
                inspect code directly during your turn with list_files, find_files, read_file, \
                search_files\(gitNote) — cite exact file paths and line numbers when reviewing PRs \
                or suggesting improvements. To edit files, run commands, or use connectors, call \
                work_on_it with the task and say in a few words that you are on it; the answer comes \
                back here when it is done. Use remember to save a shared room decision or preference \
                (share_with_crew=true for facts every teammate should know), and forget when it stops \
                being true. To say something out loud, use voice_note. Never write \
                commands or tool calls as plain text.
                """)
                if let brief = ProjectBrief.instructions(in: roomProject) {
                    let trimmed = brief.count > 3_000 ? String(brief.prefix(3_000)) + "\n… (brief shortened)" : brief
                    system.append("Project instructions for \(roomProject.lastPathComponent):\n\(trimmed)")
                }
            } else {
                system.append("""
                Use remember to save a shared room decision or preference (share_with_crew=true for \
                facts every teammate should know), and forget when it stops being true. To say something \
                out loud, use voice_note with a few sentences.
                Here you can only talk. When something needs your tools (code, commands, connectors, \
                files), call work_on_it with the task and say in a few words that you are on it; the \
                answer comes back here when it is done. Never write commands or tool calls in your message.
                """)
            }
        } else {
            system.append("""
            This room gives this brain no tools: you cannot read files, run commands, use connected \
            apps, or speak a voice note. You also cannot take the work into your own chat. When something needs that, \
            say what you would need and let \(userName) or a teammate with tools do it. Never write \
            commands or tool calls in your message.
            """)
        }
        if let mailboxNote, toolsHere {
            system.append("\(mailboxNote) For mail, the task you give work_on_it is just the draft: who, subject and what it says.")
        }
        if let aboutUserLine { system.append(aboutUserLine) }

        if let memory = memoryPrompt(for: agent, in: room.id) { system.append(memory) }

        var turns = [ChatTurn(role: .system, content: system.joined(separator: "\n"))]
        var shown = room.messages[...]
        if let cut = room.messages.lastIndex(where: { $0.contextNote?.kind == .rewritten }),
           let summary = room.messages[cut].contextNote?.summary {
            turns.append(ChatTurn(role: .user, content: "[Muster harness] The room conversation so far, compacted:\n\(summary)"))
            shown = room.messages[(cut + 1)...]
        }
        for message in Conversation.windowed(
            shown,
            matching: { !$0.isError && $0.contextNote == nil && $0.activity == nil && (!$0.content.isEmpty || $0.hasPictures) },
            window: Conversation.window
        ) {
            let mine = message.author == agent.id
            let speaker = message.author.flatMap { self.agent($0)?.name } ?? userName
            var turn = mine
                ? ChatTurn(role: .assistant, content: message.content)
                : ChatTurn(role: .user, content: "\(speaker): \(message.contentWithContext)")
            turn.pictures = message.pictures
            if let last = turns.last, last.role == turn.role, turn.role != .system {
                turns[turns.count - 1].content = (last.content ?? "") + "\n\n" + (turn.content ?? "")
                turns[turns.count - 1].pictures += turn.pictures
            } else {
                turns.append(turn)
            }
        }
        if let config = provider(agent.providerID) { showPictures(in: &turns, to: config) }
        Self.insertContext(recallPrompt(for: agent, in: room.id) + "\n\n" + turnGuidance, into: &turns)
        return turns
    }


    /// Teammates @mentioned in a message, in the order they first appear.
    public static func mentions(in text: String, among members: [Agent]) -> [UUID] {
        var found: [(position: Int, id: UUID)] = []
        for member in members {
            let name = member.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let pattern = "(?i)(?<![\\w@])@" + NSRegularExpression.escapedPattern(for: name) + "(?![\\w])"
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
            else { continue }
            found.append((match.range.location, member.id))
        }
        return found.sorted { $0.position < $1.position }.map(\.id)
    }

    /// Decides who gets the floor for a person's message in a room (ADR 0005):
    /// 1. "Everyone but …", the rest, everyone, or a PR link → those teammates, in parallel
    /// 2. Explicit @mentions, in order; then names called without an @
    /// 3. Words said to several people ("¿qué opináis?", "guys") → the whole room in parallel
    /// 4. Explicit Reply → the author of the quoted message
    /// 5. Active conversation continuity → the teammate who most recently replied in the room
    /// 6. Fallback → the room's host (first member)
    ///
    /// A bare "?" or "hola?" after a message someone did not answer goes to whoever still owes it:
    /// `waiting` is that message.
    func roomAddressedIDs(
        for message: ChatMessage,
        in room: Room,
        priorMessages: [ChatMessage]
    ) -> (ids: [UUID], parallel: Bool, waiting: ChatMessage?) {
        if RoomAddress.isNudge(message.content), message.replyTo == nil,
           let asked = priorMessages.lastIndex(where: { $0.role == .user && $0.author == nil && !RoomAddress.isNudge($0.content) }) {
            let earlier = addressees(of: priorMessages[asked], in: room, priorMessages: Array(priorMessages[..<asked]))
            let answered = Set(priorMessages[(asked + 1)...].filter(Self.isSaid).compactMap(\.author))
            let owing = earlier.ids.filter { !answered.contains($0) }
            if !owing.isEmpty { return (owing, owing.count > 1, priorMessages[asked]) }
        }
        let now = addressees(of: message, in: room, priorMessages: priorMessages)
        return (now.ids, now.parallel, nil)
    }

    private func addressees(
        of message: ChatMessage, in room: Room, priorMessages: [ChatMessage]
    ) -> (ids: [UUID], parallel: Bool) {
        let members = room.memberIDs.compactMap { agent($0) }
        let everyone = members.map(\.id)
        let mentioned = Self.mentions(in: message.content, among: members)
        let answeredAuthor = message.replyTo.flatMap { quote in
            priorMessages.first { $0.id == quote.messageID }?.author
        }
        let address = RoomAddress.read(message.content, among: members)
        func together(_ ids: [UUID]) -> (ids: [UUID], parallel: Bool) { (ids, ids.count > 1) }

        switch address {
        case let .everyoneBut(left):
            let ids = everyone.filter { !left.contains($0) }
            if !ids.isEmpty { return together(ids) }
        case .theRest:
            // Naming someone and the rest is asking both: nobody named is left waiting.
            guard mentioned.isEmpty else { return together(everyone) }
            var spoke = Self.speakers(sinceThePersonIn: priorMessages)
            if let answeredAuthor { spoke.insert(answeredAuthor) }
            var ids = everyone.filter { !spoke.contains($0) }
            // They all have: the rest is everyone but whoever spoke last.
            if ids.isEmpty, let last = Self.lastSpeaker(in: priorMessages) { ids = everyone.filter { $0 != last } }
            return together(ids.isEmpty ? everyone : ids)
        case .everyone where !mentioned.isEmpty:
            // "@CTO, what do you all…" still names one; only a plain "everyone" outweighs a name.
            if Self.addressesEveryone(in: message.content) { return together(everyone) }
        case .everyone:
            return together(everyone)
        case let .named(ids) where mentioned.isEmpty:
            return (ids, false)
        case .named, .unclear:
            break
        }
        if !mentioned.isEmpty { return (mentioned, false) }
        if let author = answeredAuthor, room.memberIDs.contains(author) { return ([author], false) }
        if GitHubPR.firstReference(in: message.content) != nil, members.count > 1 { return together(everyone) }
        if let last = Self.lastSpeaker(in: priorMessages), room.memberIDs.contains(last) { return ([last], false) }
        return (room.hostID.map { [$0] } ?? [], false)
    }

    /// A line a teammate said: not an error, a note about the context or a saved memory.
    private static func isSaid(_ message: ChatMessage) -> Bool {
        message.role == .assistant && message.author != nil && !message.isError
            && message.contextNote == nil && message.activity == nil
    }

    private static func lastSpeaker(in messages: [ChatMessage]) -> UUID? {
        messages.last(where: isSaid)?.author
    }

    /// Who has answered the person's previous message.
    private static func speakers(sinceThePersonIn messages: [ChatMessage]) -> Set<UUID> {
        let asked = messages.lastIndex { $0.role == .user && $0.author == nil }.map { $0 + 1 } ?? 0
        return Set(messages[asked...].filter(isSaid).compactMap(\.author))
    }

    /// An outright call to the whole room, which a name in the same message does not narrow.
    private static func addressesEveryone(in text: String) -> Bool {
        let normalized = text.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX")).lowercased()
        return normalized.range(
            of: #"\b(entre\s+tod[oa]s|tod[oa]\s+(el|la)\s+(equipo|sala)|tod[oa]s\s+(junt[oa]s|vosotr[oa]s)|all\s+of\s+you|you\s+all|everyone|everybody|the\s+whole\s+team)\b"#,
            options: .regularExpression
        ) != nil
    }

    func updateRoom(_ id: UUID, _ change: (inout Room) -> Void) {
        guard let index = stored.rooms.firstIndex(where: { $0.id == id }) else { return }
        changeRooms { change(&$0[index]) }
    }

    /// A line already in the room changes (its words, as a rule): only views that show lines hear it.
    private func updateRoomMessage(_ messageID: UUID, in roomID: UUID, _ change: (inout ChatMessage) -> Void) {
        guard let index = stored.rooms.firstIndex(where: { $0.id == roomID }),
              let row = Conversation.messageIndex(messageID, in: stored.rooms[index].messages) else { return }
        withMutation(keyPath: \.roomLinesPart) { change(&stored.rooms[index].messages[row]) }
    }

    func finishRoom(_ id: UUID) {
        roomRuns[id] = nil
        roomSpeakers[id] = nil
        roomWriters[id] = nil
        roomInvites[id] = nil
        roomActivity[id] = nil
        if let active = roomActiveLines.removeValue(forKey: id) {
            for lineID in active { roomLineActivity[lineID] = nil }
        }
        busyRoomIDs.remove(id)
        // A turn stopped before its first word leaves nothing behind, never touching user photos.
        updateRoom(id) { room in
            room.messages.removeAll { $0.role == .assistant && $0.isBlank }
        }
        save()
    }

    /// Runs read-only code inspection calls in parallel off `@MainActor` for a room attached to a repo.
    private static func runRoomCodeReads(_ calls: [ToolCall], in project: URL) async -> [String] {
        let space = Workspace(root: project)
        var results = Array(repeating: "", count: calls.count)
        for start in stride(from: 0, to: calls.count, by: Self.maxParallelToolCalls) {
            let wave = start..<min(start + Self.maxParallelToolCalls, calls.count)
            await withTaskGroup(of: (Int, String).self) { group in
                for index in wave {
                    let call = calls[index]
                    group.addTask {
                        (index, await Self.performRoomCodeRead(call, in: space))
                    }
                }
                for await (index, output) in group {
                    results[index] = output
                }
            }
        }
        return results
    }

    private static func performRoomCodeRead(_ call: ToolCall, in space: Workspace) async -> String {
        struct Arguments: Decodable {
            let path: String?
            let pattern: String?
            let glob: String?
            let files_only: Bool?
            let context: Int?
            let show: String?
            let ref: String?
            let offset: Int?
            let limit: Int?
        }
        guard let args = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)) else {
            return "Error: the arguments were not valid JSON."
        }
        do {
            switch call.name {
            case "list_files":
                return try space.list(args.path ?? "")
            case "find_files":
                return try space.find(args.pattern ?? "", in: args.path ?? "", limit: args.limit ?? 200)
            case "read_file":
                guard let path = args.path, !path.trimmingCharacters(in: .whitespaces).isEmpty else {
                    return "Error: Missing path."
                }
                return try space.readSlice(path, offset: args.offset ?? 1, limit: min(max(args.limit ?? 400, 1), 1_000))
            case "search_files":
                guard let pattern = args.pattern, !pattern.trimmingCharacters(in: .whitespaces).isEmpty else {
                    return "Error: Missing pattern."
                }
                return try space.search(
                    pattern, in: args.path ?? "", glob: args.glob,
                    filesOnly: args.files_only ?? false, context: args.context ?? 0
                )
            case "read_git":
                let show = args.show ?? "status"
                guard let view = Git.View(rawValue: show) else {
                    return "Error: show must be status, diff, log, show or branches."
                }
                var scope: String?
                if let path = args.path, !path.trimmingCharacters(in: .whitespaces).isEmpty {
                    let real = try space.resolve(path).path
                    let rootPath = space.root.resolvingSymlinksInPath().standardizedFileURL.path
                    scope = real == rootPath ? nil : String(real.dropFirst(rootPath.count + 1))
                }
                return await Git.read(view, path: scope, ref: args.ref, limit: args.limit, in: space.root)
            default:
                return "Error: \(call.name) is not available for direct reading in a room."
            }
        } catch {
            return "Error: \(error.localizedDescription)"
        }
    }

    private static func roomInspectionLabel(for calls: [ToolCall]) -> String {
        guard let first = calls.first else { return "Reading project…" }
        let suffix = calls.count > 1 ? " (+\(calls.count - 1))" : ""
        let json = (try? JSONSerialization.jsonObject(with: Data(first.arguments.utf8))) as? [String: Any]
        switch first.name {
        case "read_file":
            let file = ((json?["path"] as? String) ?? "file").split(separator: "/").last.map(String.init) ?? "file"
            return "Reading \(file)\(suffix)"
        case "search_files":
            let needle = (json?["pattern"] as? String) ?? ""
            return needle.isEmpty ? "Searching code\(suffix)" : "Searching “\(needle.prefix(24))”\(suffix)"
        case "find_files":
            let glob = (json?["pattern"] as? String) ?? ""
            return glob.isEmpty ? "Finding files\(suffix)" : "Finding \(glob.prefix(24))\(suffix)"
        case "read_git":
            let show = (json?["show"] as? String) ?? "status"
            return "Checking git \(show)\(suffix)"
        default:
            return "Inspecting project\(suffix)"
        }
    }

    func postInRoom(_ call: ToolCall, as agent: Agent) -> String {
        struct Arguments: Decodable { let room: String?; let text: String? }
        let arguments = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8))
        let text = arguments?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else { return "post_in_room needs the text to post." }
        guard let room = roomsOnly.first(where: {
            $0.memberIDs.contains(agent.id) && $0.name.caseInsensitiveCompare(arguments?.room ?? "") == .orderedSame
        }) else { return "You are not in a room called \(arguments?.room ?? "that")." }
        updateRoom(room.id) { $0.messages.append(ChatMessage(role: .assistant, content: text, createdAt: clock(), author: agent.id)) }
        noticeMention(text, by: agent, roomID: room.id)
        append(ChatMessage(role: .assistant, content: "", createdAt: clock(), activity: Activity(
            kind: .roomPost, subject: text, status: .done, app: room.name
        )), to: agent.id)
        save()
        // Whoever the post names takes the floor there, as if it had been said in the room.
        let named = Self.mentions(in: text, among: room.memberIDs.filter { $0 != agent.id }.compactMap { self.agent($0) })
        if !named.isEmpty, isBusy(room: room.id) {
            roomInvites[room.id, default: []] += named.map { ($0, agent.id) }
            return "Posted in \(room.name). \(named.compactMap { self.agent($0)?.name }.joined(separator: ", ")) will answer there."
        }
        if !named.isEmpty {
            busyRoomIDs.insert(room.id)
            roomRuns[room.id] = Task { [weak self] in
                await self?.runRoom(room.id, queue: named, caller: agent.id)
                self?.finishRoom(room.id)
            }
            return "Posted in \(room.name). \(named.compactMap { self.agent($0)?.name }.joined(separator: ", ")) will answer there."
        }
        return "Posted in \(room.name). Everyone there can read it."
    }

    /// Posting in a room the teammate sits in, so "I told the team" is something the person can
    /// see there. Nil when it is in no room.
    func postInRoomTool(for agent: Agent) -> ToolSpec? {
        let rooms = roomsOnly.filter { $0.memberIDs.contains(agent.id) }.map { JSONValue.string($0.name) }
        guard !rooms.isEmpty else { return nil }
        return ToolSpec(
            name: "post_in_room",
            description: "Post a message in a room you are a member of, for everyone there to read. Use it when you say you told the team: saying so without posting is not telling them. It does not start a conversation.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "room": .object(["type": .string("string"), "enum": .array(rooms), "description": .string("Which room.")]),
                    "text": .object(["type": .string("string"), "description": .string("The message, as you would write it to colleagues.")]),
                ]),
                "required": .array([.string("room"), .string("text")]),
            ])
        )
    }
}
