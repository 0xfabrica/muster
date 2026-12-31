import Foundation

/// The teammate's folder: file and command tools, saved output, git and what it made (ADR 0006, ADR
/// 0015, ADR 0033).
extension AppModel {
    /// Runs one of the workspace tools where the answer works, `destination`: a card, a yes when it
    /// needs one, and the destination checked again before anything is sent (ADR 0075).
    func useWorkspace(_ call: ToolCall, as agent: Agent, at destination: Destination) async -> String {
        guard let arguments = try? JSONDecoder().decode(WorkspaceArguments.self, from: Data(call.arguments.utf8)) else {
            return "Error: the arguments were not valid JSON."
        }
        // Re-read the teammate for every call, so turning full access or web trust on or off takes
        // effect from the next tool call instead of waiting for the next turn.
        let current = self.agent(agent.id) ?? agent
        let space = localWorkspace(for: agent.id)
        try? space?.prepare()

        let kind: Activity.Kind
        let subject: String
        switch call.name {
        case "list_files": (kind, subject) = (.list, arguments.path ?? "")
        case "find_files": (kind, subject) = (.list, arguments.pattern ?? arguments.path ?? "*")
        case "read_file": (kind, subject) = (.read, arguments.path ?? "")
        case "write_file": (kind, subject) = (.write, arguments.path ?? "")
        case "edit_file": (kind, subject) = (.edit, arguments.path ?? "")
        case "search_files": (kind, subject) = (.search, arguments.pattern ?? "")
        case "read_git": (kind, subject) = (.git, arguments.show ?? "status")
        case "run_command": (kind, subject) = (.command, arguments.command ?? "")
        default: (kind, subject) = (.web, arguments.url ?? "")
        }
        if kind == .git, Git.View(rawValue: subject) == nil {
            return "Error: show must be status, diff, log, show or branches."
        }
        guard kind == .list || !subject.trimmingCharacters(in: .whitespaces).isEmpty else {
            return "Error: Missing \(kind == .command ? "command" : kind == .web ? "url" : kind == .search ? "pattern" : "path")."
        }

        let background = kind == .command && arguments.background == true
        if background {
            guard destination.isLocal || isServer else {
                return "Error: a command cannot run in the background in a remote workspace. Run it without background."
            }
            if let refusal = Jobs.refusal(starting: agent.id, among: jobs.all) { return "Error: \(refusal)" }
            let serverJobs = serverJobs(of: agent.id)
            if serverJobs.count(where: { $0.wasTold == false }) >= Self.mostEndedJobs {
                return "Error: too many job endings are pending. Finish this answer before starting more background jobs."
            }
            if serverJobs.count(where: \.isGoing) >= Jobs.perTeammate {
                return "Error: you already run \(Jobs.perTeammate) jobs, the most one teammate may. Stop one with job_kill first."
            }
        }
        // No card for something that could not run anyway.
        if let problem = whyNothingRuns(at: destination, for: agent.id) { return "Error: \(problem.localizedDescription)" }

        if let place = destination.remote {
            guard let operation = background ? .job(subject) : arguments.operation(of: call.name) else { return DestinationPolicy.refusal(call.name) }
            return await useRemoteWorkspace(
                operation, showing: Activity(kind: kind, subject: subject, reason: arguments.reason), as: agent, at: place
            )
        }

        // Full access lets commands and pages through with nothing in the way: no card, no profile.
        let needsApproval = !current.fullAccess && (kind == .command || (kind == .web && !current.trustsWeb))
        guard let card = await showCard(
            Activity(kind: kind, subject: subject, reason: arguments.reason), to: agent.id, asking: needsApproval
        ) else { return saidNo }
        // The yes was for one destination. It may have moved, gone or dropped while the card waited.
        if let problem = whyNothingRuns(at: destination, for: agent.id) {
            settle(card.id, of: agent.id, .failed, output: problem.localizedDescription)
            return "Error: \(problem.localizedDescription)"
        }

        // A write or an edit keeps what it replaces first, for the person's Restore (ADR 0041).
        var checkpoint: (saved: Checkpoint, space: Workspace)?
        if kind == .write || kind == .edit, let space,
           let saved = try? checkpoints.record(before: subject, in: space, agentID: agent.id, messageID: card.id, now: clock()) {
            checkpoint = (saved, space)
            updateMessage(card.id, in: agent.id) { $0.activity?.checkpointed = true }
        }
        do {
            let outcome: WorkspaceOutcome
            if let operation = arguments.operation(of: call.name), !background {
                outcome = try await executor(at: destination, in: space, for: current).perform(operation)
                if let result = outcome.command {
                    showEnd(of: result, on: card.id, of: agent.id)
                    return outcome.text
                }
            } else if background, let space {
                // The approval above is the same card a foreground command gets.
                let job = try jobs.start(
                    subject, in: space.root, agentID: agent.id, fenced: !current.fullAccess, cardID: card.id
                )
                updateMessage(card.id, in: agent.id) { $0.activity?.jobID = job.id }
                save()
                if case let .failed(why) = job.status { return "Error: \(job.id) could not start: \(why)" }
                return "Started job \(job.id): \(subject). It keeps running after this call; use job_output to read it."
            } else {
                guard destination.isLocal, let url = URL(string: subject),
                      ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                    throw WorkspaceError.outside(subject)
                }
                outcome = WorkspaceOutcome(try await readWeb(url))
            }
            settle(card.id, of: agent.id, .done, output: outcome.shown ?? Retention.headTail(outcome.text, limit: 2_000))
            if let checkpoint {
                checkpoints.settle(checkpoint.saved.id, agentID: agent.id, in: checkpoint.space)
                restorable = checkpoints.messageIDs()
            }
            return outcome.text
        } catch {
            if let checkpoint {
                checkpoints.discard(checkpoint.saved.id, agentID: agent.id)
                updateMessage(card.id, in: agent.id) { $0.activity?.checkpointed = nil }
            }
            let problem = kind == .web && (error as? WorkspaceError) != nil
                ? "Only http and https addresses can be read."
                : error.localizedDescription
            settle(card.id, of: agent.id, .failed, output: problem)
            return "Error: \(problem)"
        }
    }

    /// A command's end on its card.
    func showEnd(of result: CommandResult, on cardID: UUID, of agentID: UUID) {
        let code = result.timedOut || result.stopped ? nil : result.exitCode
        var preview = Retention.headTail(redactedSecrets(result.output), limit: 2_000)
        if result.timedOut { preview += "\n(stopped after \(CommandResult.seconds(result.timeout)))" }
        else if result.stopped { preview += "\n(stopped)" }
        updateMessage(cardID, in: agentID) {
            $0.activity?.status = code == 0 ? .done : .failed
            $0.activity?.commandExitCode = code
            $0.activity?.output = preview
        }
    }

    /// The files a teammate touched most recently in its workspace, newest first.
    public func recentFiles(of agentID: UUID, limit: Int = 6) -> [URL] {
        guard let root = localWorkspace(for: agentID)?.root else { return [] }
        let files = Workspace.files(under: root).map { url in
            (url, (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast)
        }
        return files.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    /// Points a teammate at a folder of the person's, or back at its own with nil.
    public func setProject(_ folder: URL?, for agentID: UUID) {
        guard let index = rest.agents.firstIndex(where: { $0.id == agentID }),
              rest.agents[index].destination.isLocal else { return }
        state.agents[index].project = folder?.resolvingSymlinksInPath().standardizedFileURL.path
        save()
    }

    /// Reads the project's git state again; the panel calls it as the conversation moves.
    public func refreshGit(for agentID: UUID) async {
        guard let project = agent(agentID)?.projectURL else {
            gitStatuses[agentID] = nil
            return
        }
        gitStatuses[agentID] = await Git.status(of: project)
    }

    /// Reads back what `ToolOutput` saved when a result was too long for the model's context.
    func useReadOutput(_ call: ToolCall, as agent: Agent) async -> String {
        struct Arguments: Decodable {
            let name: String?
            let path: String?
            let offset: Int?
            let limit: Int?
        }
        guard let arguments = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)) else {
            return "Error: read_output takes {\"name\":\"…\"}, with optional offset and limit."
        }
        let name = (arguments.name ?? arguments.path ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return "Error: read_output needs the name of a saved output." }
        let card = addCard(Activity(kind: .read, subject: name), to: agent.id)
        let store = spillStore(for: agent.id)
        let offset = max(arguments.offset ?? 1, 1)
        let limit = min(max(arguments.limit ?? 200, 1), 400)
        do {
            let text = try await Task.detached(priority: .userInitiated) {
                try store.read(name, offset: offset, limit: limit)
            }.value
            settle(card.id, of: agent.id, .done, output: Retention.headTail(text, limit: 2_000))
            return text
        } catch {
            settle(card.id, of: agent.id, .failed, output: error.localizedDescription)
            return "Error: \(error.localizedDescription)"
        }
    }

    nonisolated static func spillFolder(for agentID: UUID, beside stateFile: URL) -> URL {
        stateFile.deletingLastPathComponent()
            .appendingPathComponent("Spill", isDirectory: true)
            .appendingPathComponent(agentID.uuidString, isDirectory: true)
    }

    /// Where long tool output waits for `read_output`: Muster's own folder, never the project, so a
    /// repository never gains files nobody asked for (ADR 0033).
    func spillStore(for agentID: UUID) -> ToolSpill {
        ToolSpill(root: Self.spillFolder(for: agentID, beside: store.fileURL))
    }

    /// What a teammate made in its chat, newest first: files, tables, charts, documents and
    /// voice notes.
    public func work(of agentID: UUID) -> [WorkItem] {
        TeammateWork.items(in: messages(for: agentID))
    }

    /// Where a file a teammate made is now, or nil when it has gone.
    public func workFile(_ item: WorkItem, of agentID: UUID) -> URL? {
        guard let path = item.path, let url = try? localWorkspace(for: agentID)?.resolve(path),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }
}

/// What the model sends with a workspace tool.
private struct WorkspaceArguments: Decodable {
    let path: String?
    let content: String?
    let command: String?
    let url: String?
    let reason: String?
    let old_text: String?
    let new_text: String?
    let replace_all: Bool?
    let edits: [Workspace.TextEdit]?
    let pattern: String?
    let glob: String?
    let files_only: Bool?
    let context: Int?
    let timeout: Int?
    let background: Bool?
    let show: String?
    let ref: String?
    let offset: Int?
    let limit: Int?

    /// The call as an executor takes it, or nil for a tool that is not about the workspace.
    func operation(of tool: String) -> WorkspaceOperation? {
        switch tool {
        case "list_files":
            .list(path: path ?? "")
        case "find_files":
            .find(pattern: pattern ?? "", path: path ?? "", limit: limit ?? 200)
        case "read_file":
            .read(path: path ?? "", offset: offset ?? 1, limit: min(max(limit ?? 400, 1), 1_000))
        case "write_file":
            .write(path: path ?? "", content: content ?? "")
        case "edit_file":
            .edit(path: path ?? "", edits: edits ?? [
                Workspace.TextEdit(old_text: old_text ?? "", new_text: new_text ?? "", replace_all: replace_all),
            ])
        case "search_files":
            .search(pattern: pattern ?? "", path: path ?? "", glob: glob, filesOnly: files_only ?? false, context: context ?? 0)
        case "read_git":
            .git(show.flatMap(Git.View.init) ?? .status, path: path, ref: ref, limit: limit)
        case "run_command":
            .command(command ?? "", timeout: TimeInterval(min(max(timeout ?? 60, 1), 600)))
        default:
            nil
        }
    }
}
