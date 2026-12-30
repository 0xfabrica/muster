import Foundation

/// The teammate's folder: file and command tools, saved output, git and what it made (ADR 0006, ADR
/// 0015, ADR 0033).
extension AppModel {
    func useWorkspace(_ call: ToolCall, as agent: Agent) async -> String {
        struct Arguments: Decodable {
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
        }
        guard let arguments = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)) else {
            return "Error: the arguments were not valid JSON."
        }
        let space = workspace(for: agent.id)
        // Re-read the teammate for every call, so turning full access or web trust on or off takes
        // effect from the next tool call instead of waiting for the next turn.
        let current = self.agent(agent.id) ?? agent
        try? space.prepare()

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
        if background, let refusal = Jobs.refusal(starting: agent.id, among: jobs.all) {
            return "Error: \(refusal)"
        }

        // Full access lets commands and pages through with nothing in the way: no card, no profile.
        let needsApproval = !current.fullAccess && (kind == .command || (kind == .web && !current.trustsWeb))
        guard let card = await showCard(
            Activity(kind: kind, subject: subject, reason: arguments.reason), to: agent.id, asking: needsApproval
        ) else { return saidNo }

        // A write or an edit keeps what it replaces first, for the person's Restore (ADR 0041).
        var checkpoint: Checkpoint?
        if kind == .write || kind == .edit {
            checkpoint = try? checkpoints.record(before: subject, in: space, agentID: agent.id, messageID: card.id, now: clock())
            if checkpoint != nil { updateMessage(card.id, in: agent.id) { $0.activity?.checkpointed = true } }
        }
        do {
            let output: String
            /// What the card shows when it differs from what the model reads (an edit's diff).
            var shown: String?
            switch kind {
            case .cloudComputer: return "Cloud computers must use the separate Daytona tool."
            case .list where call.name == "find_files":
                let pattern = arguments.pattern ?? ""
                let folder = arguments.path ?? ""
                let limit = arguments.limit ?? 200
                output = try await Task.detached(priority: .userInitiated) {
                    try space.find(pattern, in: folder, limit: limit)
                }.value
            case .list:
                output = try await Task.detached(priority: .userInitiated) {
                    try space.list(subject)
                }.value
            case .read:
                let offset = arguments.offset ?? 1
                let limit = min(max(arguments.limit ?? 400, 1), 1_000)
                output = try await Task.detached(priority: .userInitiated) {
                    try space.readSlice(subject, offset: offset, limit: limit)
                }.value
            case .write:
                let content = arguments.content ?? ""
                let bytes = try await Task.detached(priority: .userInitiated) {
                    try space.write(subject, content)
                }.value
                output = "Saved \(bytes) bytes."
            case .edit:
                let batch = arguments.edits ?? [
                    Workspace.TextEdit(
                        old_text: arguments.old_text ?? "",
                        new_text: arguments.new_text ?? "",
                        replace_all: arguments.replace_all
                    ),
                ]
                let edit = try await Task.detached(priority: .userInitiated) {
                    try space.editMultiple(subject, edits: batch)
                }.value
                output = edit.summary
                shown = edit.diff
            case .search:
                let folder = arguments.path ?? ""
                let glob = arguments.glob
                let filesOnly = arguments.files_only ?? false
                let context = arguments.context ?? 0
                output = try await Task.detached(priority: .userInitiated) {
                    try space.search(subject, in: folder, glob: glob, filesOnly: filesOnly, context: context)
                }.value
            case .git:
                let view = Git.View(rawValue: subject) ?? .status
                var scope: String?
                if let path = arguments.path, !path.trimmingCharacters(in: .whitespaces).isEmpty {
                    let real = try space.resolve(path).path
                    let rootPath = space.root.resolvingSymlinksInPath().standardizedFileURL.path
                    scope = real == rootPath ? nil : String(real.dropFirst(rootPath.count + 1))
                }
                output = await Git.read(view, path: scope, ref: arguments.ref, limit: arguments.limit, in: space.root)
            case .command where background:
                // The approval above is the same card a foreground command gets.
                let job = try jobs.start(
                    subject, in: space.root, agentID: agent.id, fenced: !current.fullAccess, cardID: card.id
                )
                updateMessage(card.id, in: agent.id) { $0.activity?.jobID = job.id }
                save()
                if case let .failed(why) = job.status { return "Error: \(job.id) could not start: \(why)" }
                return "Started job \(job.id): \(subject). It keeps running after this call; use job_output to read it."
            case .command:
                let seconds = TimeInterval(min(max(arguments.timeout ?? 60, 1), 600))
                // Full access runs with the Mac's own permissions. Everyone else gets Muster's
                // fence, the outer one when Muster already runs inside a sandbox, and a refusal
                // when there is no sandbox at all.
                let result: CommandResult
                if current.fullAccess {
                    result = await CommandRunner.run(subject, in: space.root, timeout: seconds, sandboxed: false)
                } else {
                    result = await CommandRunner.runFenced(subject, in: space.root, timeout: seconds)
                }
                let code = result.timedOut || result.stopped ? nil : result.exitCode
                var preview = Retention.headTail(result.output, limit: 2_000)
                if result.timedOut { preview += "\n(stopped after \(CommandResult.seconds(seconds)))" }
                else if result.stopped { preview += "\n(stopped)" }
                updateMessage(card.id, in: agent.id) {
                    $0.activity?.status = code == 0 ? .done : .failed
                    $0.activity?.commandExitCode = code
                    $0.activity?.output = preview
                }
                return result.summary
            case .remember, .forget, .schedule, .unschedule, .connector, .skill, .macApp, .google, .openApps, .lookAt, .operate, .handOver, .loginRequest, .fillLogin, .fillCard, .fillAddress, .backup, .roomPost, .picture:
                output = "That is not a workspace tool."
            case .web:
                guard let url = URL(string: subject), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                    throw WorkspaceError.outside(subject)
                }
                output = try await readWeb(url)
            }
            settle(card.id, of: agent.id, .done, output: shown ?? Retention.headTail(output, limit: 2_000))
            if let checkpoint {
                checkpoints.settle(checkpoint.id, agentID: agent.id, in: space)
                restorable = checkpoints.messageIDs()
            }
            return output
        } catch {
            if let checkpoint {
                checkpoints.discard(checkpoint.id, agentID: agent.id)
                updateMessage(card.id, in: agent.id) { $0.activity?.checkpointed = nil }
            }
            let problem = kind == .web && (error as? WorkspaceError) != nil
                ? "Only http and https addresses can be read."
                : error.localizedDescription
            settle(card.id, of: agent.id, .failed, output: problem)
            return "Error: \(problem)"
        }
    }

    /// The files a teammate touched most recently in its workspace, newest first.
    public func recentFiles(of agentID: UUID, limit: Int = 6) -> [URL] {
        let root = workspace(for: agentID).root
        let files = Workspace.files(under: root).map { url in
            (url, (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast)
        }
        return files.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    /// Points a teammate at a folder of the person's, or back at its own with nil.
    public func setProject(_ folder: URL?, for agentID: UUID) {
        guard let index = rest.agents.firstIndex(where: { $0.id == agentID }) else { return }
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
        guard let path = item.path, let url = try? workspace(for: agentID).resolve(path),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }
}
