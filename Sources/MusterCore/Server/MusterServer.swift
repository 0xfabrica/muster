import Foundation

/// Muster without a window: the same engine, kept going on a Linux machine of the owner's (ADR 0078). It
/// connects to the workspaces beside it, picks up what it was doing, runs routines when they are due, and
/// listens to its owner on a private socket. What it does and refuses is the engine's to say, not this class's.
@MainActor
public final class MusterServer {
    public static let version = "0.1"

    let configuration: ServerConfiguration
    let file: ServerFile
    private(set) var model: AppModel!
    let log: ServerLog
    let startedAt: Date
    private let clock: @Sendable () -> Date
    private var lock: ServerLock?
    private var control: ServerControl?
    private var loops: [Task<Void, Never>] = []

    /// What tests put in place of the outside.
    struct Outside {
        var makeProvider: AppModel.ProviderFactory?
        var reach: ((ServerConfiguration.Workspace) -> any RemoteTransport)?
        var pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        var clock: @Sendable () -> Date = { .now }
        /// How often it looks for routines that are due and workspaces that are lost.
        var tick: Duration = .seconds(5)
    }

    private let outside: Outside

    public convenience init(_ configuration: ServerConfiguration, log: ServerLog = ServerLog()) {
        self.init(configuration, log: log, outside: Outside())
    }

    init(_ configuration: ServerConfiguration, log: ServerLog = ServerLog(), outside: Outside) {
        self.configuration = configuration
        self.log = log
        self.outside = outside
        clock = outside.clock
        startedAt = outside.clock()
        file = ServerFile(folder: configuration.data)
    }

    /// Opens the data and starts. Throws, having changed nothing, when anything is not as it should be.
    public func start() async throws {
        do {
            try await open()
        } catch {
            stop()
            throw error
        }
    }

    private func open() async throws {
        #if !os(macOS)
        BrokenPipes.areOnlyErrors
        #endif
        try configuration.check()
        try FileManager.default.createDirectory(at: file.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        lock = try ServerLock(file.lockFile)
        let key = try FileSecretStore.read(configuration.provider.keyFile)
        log.hide(key)

        let state = try configuration.applied(to: file.open(), clock: clock())
        try file.store.save(state)
        let secrets = FileSecretStore(files: [ServerConfiguration.providerID.uuidString: configuration.provider.keyFile])
        let model: AppModel
        if let makeProvider = outside.makeProvider {
            model = AppModel(host: .server, store: file.store, secrets: secrets, makeProvider: makeProvider, clock: clock, pause: outside.pause)
        } else {
            model = AppModel(host: .server, store: file.store, secrets: secrets, clock: clock, pause: outside.pause)
        }
        if let problem = model.loadError { throw ServerProblem(problem) }
        // The engine offers every provider it knows. This server has one.
        model.keepOnlyProvider(ServerConfiguration.providerID)
        model.remoteApprovalLifetime = (configuration.approvalHours ?? 24) * 3_600
        let reach = outside.reach ?? { SocketTransport(path: $0.socket) }
        let places = configuration.workspaces
        model.reachWorkspace = { workspace in places.first { $0.id == workspace.id }.map(reach) }
        model.onServerEvent = { [log] in log.note($0, $1) }
        self.model = model
        model.noteServer("started")
        model.waitForAnswersAgain()
        try model.saveNow()

        control = try ServerControl(path: configuration.control) { [weak self] in await self?.answer($0) ?? .failure("It is closing.") }
        for workspace in places { loops.append(Task { [weak self] in await self?.keepConnected(workspace.id, named: workspace.name) }) }
        loops.append(Task { [weak self] in await self?.keepTime() })
        log.note("started", ["version": Self.version, "schema": "\(ServerRecord.currentSchema)", "held": "\(model.rest.server?.isHeld == true)"])
    }

    /// Ends without ending the work: what is open is picked up by the next start.
    public func stop() {
        control?.stop()
        control = nil
        for loop in loops { loop.cancel() }
        loops = []
        if let model {
            try? model.saveNow()
            log.note("stopped")
        }
        lock = nil
    }

    /// Asks a running server, from another process.
    public nonisolated static func ask(_ request: ControlRequest, at path: String) throws -> ControlAnswer { try ServerControl.ask(request, at: path) }

    /// Puts a copy back. Refused while a server runs on that data. Returns where what was there is kept.
    public nonisolated static func restore(_ copy: String, with configuration: ServerConfiguration) throws -> String? {
        let file = ServerFile(folder: configuration.data)
        try FileManager.default.createDirectory(at: file.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let lock = try ServerLock(file.lockFile)
        defer { withExtendedLifetime(lock) {} }
        return try file.restore(copy, at: .now)?.path
    }

    private func keepConnected(_ id: UUID, named name: String) async {
        var wait = 1
        while !Task.isCancelled {
            if model.remoteStatus(of: id) == .connected {
                wait = 1
                await model.checkWorkspace(id)
                if model.remoteStatus(of: id) != .connected {
                    log.note("workspace lost", ["workspace": id.uuidString])
                    continue
                }
                await model.clearUp(in: id)
            } else {
                do {
                    try await model.connectRemoteWorkspace(id)
                    guard !Task.isCancelled else { return }
                    log.note("workspace connected", ["workspace": id.uuidString])
                    await model.clearUp(in: id)
                    await model.lookAtJobs()
                } catch {
                    if wait == 1 { log.note("workspace not reached", ["workspace": id.uuidString, "why": error.localizedDescription]) }
                    wait = min(wait * 2, 12)
                }
            }
            for _ in 0..<wait where !Task.isCancelled { try? await Task.sleep(for: outside.tick) }
        }
    }

    private func keepTime() async {
        while !Task.isCancelled {
            model.flushPendingCloses()
            await model.lookAtJobs()
            for id in model.runDueRoutines() { log.note("routine due", ["routine": id.uuidString]) }
            try? await Task.sleep(for: outside.tick)
        }
    }

    // MARK: Its owner's commands

    func answer(_ request: ControlRequest) async -> ControlAnswer {
        do {
            return try .success(await perform(request))
        } catch {
            return .failure(log.hidden(error.localizedDescription))
        }
    }

    private func teammate(_ named: String?) throws -> Agent {
        guard let named else { throw ServerProblem("Say which teammate.") }
        guard let agent = model.agents.first(where: { $0.id.uuidString == named.uppercased() || $0.name.caseInsensitiveCompare(named) == .orderedSame })
        else { throw ServerProblem("There is no teammate called \(named).") }
        return agent
    }

    private func identifier(_ text: String?, _ what: String) throws -> UUID {
        guard let text, let id = UUID(uuidString: text) else { throw ServerProblem("Say which \(what), by its id.") }
        return id
    }

    /// The longest message its owner can send.
    static let largestMessage = 64 * 1024

    private func perform(_ request: ControlRequest) async throws -> JSONValue {
        guard request.v == ControlRequest.version else { throw ServerProblem("This server speaks version \(ControlRequest.version).") }
        switch request.op {
        case "health": return health()
        case "teammates": return .array(model.agents.map(describe))
        case "send":
            let agent = try teammate(request.teammate)
            let text = (request.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw ServerProblem("There is nothing to send.") }
            guard text.utf8.count <= Self.largestMessage else { throw ServerProblem("That is too long to send at once.") }
            guard model.rest.server?.isHeld != true else { throw ServerProblem("This server was restored from a copy and is held. Look at it, then say `resume`.") }
            let id = try request.id.map { try identifier($0, "message") } ?? UUID()
            let isNew = try model.take(text, id: id, for: agent.id)
            return .object(["message": .string(id.uuidString), "new": .bool(isNew), "teammate": .string(agent.id.uuidString)])
        case "messages":
            let agent = try teammate(request.teammate)
            return .array(model.messages(for: agent.id).suffix(min(max(request.limit ?? 50, 1), 500)).map(describe))
        case "card":
            let id = try identifier(request.card, "card")
            for agent in model.agents { if let message = model.message(id, in: agent.id), message.activity != nil { return describe(message) } }
            throw ServerProblem("There is no such card.")
        case "answer":
            let id = try identifier(request.card, "card")
            guard let approve = request.approve else { throw ServerProblem("Say yes or no.") }
            switch model.answerCard(id, approve: approve) {
            case .taken: return .object(["taken": .bool(true)])
            case let .already(status): return .object(["taken": .bool(false), "status": .string(status.rawValue)])
            case let .notNow(why): throw ServerProblem("\(why) The card still waits.")
            case .unknown: throw ServerProblem("There is no such card.")
            }
        case "stop":
            let agent = try teammate(request.teammate)
            // It stops whether or not that can be written down.
            model.stopRun(of: agent.id)
            do { try model.saveNow() } catch {
                throw ServerProblem("\(agent.name) was stopped, but that could not be saved, so a restart may pick its work up: \(error.localizedDescription)")
            }
            return describe(agent)
        case "unblock":
            let agent = try teammate(request.teammate)
            try model.unblock(agent.id)
            return describe(agent)
        case "events":
            let (events, gap) = model.rest.server?.journal.after(request.after ?? 0, limit: min(request.limit ?? 500, 1_000)) ?? ([], true)
            return .object([
                "server": .string(model.rest.server?.id.uuidString ?? ""), "gap": .bool(gap),
                "events": try JSONValue(encoding: events),
            ])
        case "jobs": return .array((model.rest.server?.jobs ?? []).map { job in
            .object(["id": .string(job.id.uuidString), "name": .string(job.name), "teammate": .string(job.agentID.uuidString),
                     "status": .string(job.status.rawValue), "stopping": .bool(job.isStopping), "command": .string(job.command), "exitCode": job.exitCode.map { .number(Double($0)) } ?? .null])
        })
        case "routines": return .array(model.rest.routines.map(describe))
        case "routine-add":
            let agent = try teammate(request.teammate)
            guard let title = request.title, let text = request.text, let schedule = request.schedule, schedule.kind != .once else {
                throw ServerProblem("A routine needs a title, what to do and when.")
            }
            let routine = try model.addServerRoutine(for: agent.id, title: title, instructions: text, schedule: schedule, dryRun: request.dryRun)
            return describe(routine)
        case "routine-set":
            let id = try identifier(request.routine, "routine")
            guard let routine = model.rest.routines.first(where: { $0.id == id }) else { throw ServerProblem("There is no such routine.") }
            try model.commit {
                if let enabled = request.enabled { model.setRoutineEnabled(enabled, for: routine.id) }
                if request.dryRun == false { model.promoteRoutineFromDryRun(routine.id) }
            }
            return describe(model.rest.routines.first { $0.id == id }!)
        case "routine-remove":
            let id = try identifier(request.routine, "routine")
            try model.commit { model.deleteRoutine(id) }
            return .bool(true)
        case "resume":
            try model.endHold()
            return health()
        case "backup":
            guard let path = request.path else { throw ServerProblem("Say where to put the copy.") }
            try model.saveNow()
            try ServerFile.copy(model.state, to: path, at: clock())
            log.note("copied")
            return .string(path)
        default: throw ServerProblem("This server does not do that.")
        }
    }

    /// `ok` is about the server itself. `ready` also needs what it works with.
    private func health() -> JSONValue {
        let workspaces = configuration.workspaces.map { workspace -> JSONValue in
            let status = switch model.remoteStatus(of: workspace.id) {
            case .connected: "connected"
            case .connecting: "connecting"
            case .disconnected: "not connected"
            case .lost: "lost"
            }
            return .object(["name": .string(workspace.name), "status": .string(status)])
        }
        let key = (try? FileSecretStore.read(configuration.provider.keyFile)) != nil
        let ok = model.saveError == nil && model.loadError == nil
        let connected = configuration.workspaces.allSatisfy { model.remoteStatus(of: $0.id) == .connected }
        let server = model.rest.server
        return .object([
            "ok": .bool(ok), "ready": .bool(ok && key && connected && server?.isHeld != true),
            "version": .string(Self.version), "schema": .number(Double(ServerRecord.currentSchema)),
            "server": .string(server?.id.uuidString ?? ""), "held": .bool(server?.isHeld == true),
            "key": .bool(key), "workspaces": .array(workspaces),
            "open": .number(Double(server?.runs.count { $0.status == .open } ?? 0)),
            "jobs": .number(Double(server?.jobs.count(where: \.isGoing) ?? 0)),
            "blocked": .number(Double(server?.blocks?.count ?? 0)),
            "waiting": .number(Double(model.agents.count { model.isWaitingForApproval($0.id) })),
            "lastEvent": .number(Double((server?.journal.next ?? 1) - 1)),
        ])
    }

    private func describe(_ agent: Agent) -> JSONValue {
        let card = model.pendingApproval(of: agent.id)
        let run = model.rest.server?.runs.last { $0.agentID == agent.id }
        // A run that ended blocked stays so in the history. Whether its teammate is still held is `block`.
        // Open and with nobody at it: a step is being asked about, or its workspace is not there.
        let block = model.block(of: agent.id)
        let status = card != nil ? "waiting" : block != nil ? "blocked" : run?.status == .open ? (model.isStreaming(agent.id) ? "working" : "recovering")
            : !model.unsettledSteps(of: agent.id).isEmpty ? "recovering" : run.flatMap { $0.status == .blocked ? nil : $0.status.rawValue } ?? "idle"
        return .object([
            "id": .string(agent.id.uuidString), "name": .string(agent.name), "status": .string(status),
            "card": card.map { .string($0.id.uuidString) } ?? .null, "note": (block?.why ?? (run?.status == .blocked ? nil : run?.note)).map(JSONValue.string) ?? .null,
            "problem": model.destinationProblem(of: agent.id).map { .string($0.localizedDescription) } ?? .null,
        ])
    }

    /// A message as it is, and a card with everything a yes would be for.
    private func describe(_ message: ChatMessage) -> JSONValue {
        var fields: [String: JSONValue] = [
            "id": .string(message.id.uuidString), "role": .string(message.role.rawValue),
            "at": .string(message.createdAt.ISO8601Format()), "text": .string(message.content), "error": .bool(message.isError),
        ]
        if let activity = message.activity {
            var card: [String: JSONValue] = [
                "kind": .string(activity.kind.rawValue), "status": .string(activity.status.rawValue),
                "output": activity.output.map(JSONValue.string) ?? .null, "reason": activity.reason.map(JSONValue.string) ?? .null,
            ]
            if let step = activity.remote {
                card["workspace"] = .string(step.name)
                card["root"] = .string(step.destination.root)
                card["subject"] = .string(step.subject)
                card["change"] = step.preview.map(JSONValue.string) ?? .null
                card["details"] = .array((step.details ?? []).map { .object(["label": .string($0.label), "value": .string($0.value)]) })
                card["expires"] = .string(step.expiresAt.ISO8601Format())
                card["fate"] = .string(step.fate.rawValue)
            }
            fields["card"] = .object(card)
        }
        return .object(fields)
    }

    private func describe(_ routine: Routine) -> JSONValue {
        .object([
            "id": .string(routine.id.uuidString), "title": .string(routine.title), "enabled": .bool(routine.enabled),
            "dryRun": .bool(routine.dryRun), "next": .string(routine.nextRun.ISO8601Format()),
            "last": routine.lastRun.map { .string($0.ISO8601Format()) } ?? .null, "here": .bool(model.runsHere(routine)),
        ])
    }
}

extension AppModel {
    func keepOnlyProvider(_ id: UUID) { state.providers.removeAll { $0.id != id } }

    func noteServer(_ status: String) { state.server?.journal.record(.server, status: status, at: clock()) }

    /// Cards that waited across the restart still stop counting when they were going to.
    func waitForAnswersAgain() {
        for record in rest.pendingApprovals where record.step != nil {
            guard let remote = message(record.id, in: record.agentID)?.activity?.remote else { continue }
            expire(record.id, after: max(remote.expiresAt.timeIntervalSince(clock()), 0))
        }
    }

    /// A routine of this server's. It is saved before it is said to be there.
    func addServerRoutine(for agentID: UUID, title: String, instructions: String, schedule: Schedule, dryRun: Bool?) throws -> Routine {
        guard let owner = rest.server?.id else { throw ServerProblem("This is not a server.") }
        return try commit {
            let routine = addRoutine(for: agentID, title: title, instructions: instructions, schedule: schedule, dryRun: dryRun)
            guard let index = rest.routines.firstIndex(where: { $0.id == routine.id }) else { return routine }
            state.routines[index].owner = owner
            return state.routines[index]
        }
    }

    /// The owner looked at what a copy had and says to go on. Routines stay off until each is turned on.
    func endHold() throws {
        guard rest.server?.isHeld == true else { return }
        try commit {
            state.server?.isHeld = false
            noteServer("resumed")
        }
    }
}

extension JSONValue {
    init(encoding value: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        self = try JSONDecoder().decode(JSONValue.self, from: encoder.encode(value))
    }
}
