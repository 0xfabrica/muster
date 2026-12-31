import Foundation

/// Where the engine runs: a Mac with a person in front, or a server that goes on by itself (ADR 0078).
public enum EngineHost: Sendable {
    case mac
    case server
}

/// What only Muster Server keeps beside the conversations. It is one part of the state, so a run, its
/// cards and its events are always written together or not at all.
public struct ServerRecord: Codable, Equatable, Sendable {
    /// Goes up when an older server could not make sense of the file. One from a newer server is not opened.
    public static let currentSchema = 1

    public var schema = Self.currentSchema
    /// This server's own. A routine runs only where it belongs, and never in a second copy.
    public var id = UUID()
    public var runs: [RunRecord] = []
    public var journal = Journal()
    public var jobs: [ServerJob] = []
    /// Steps that left and nobody has told about. Nil only in a file from before they were kept (`fillSentSteps`).
    public var steps: [SentStep]? = []
    /// What became of steps, for the teammates that asked for them.
    public var reports: [StepReport]? = []
    /// Teammates that wait for their owner.
    public var blocks: [UUID: TeammateBlock]? = [:]
    /// Teammates whose reads in their workspace need no card, because the owner said so.
    public var readsFreely: Set<UUID> = []
    /// Set by a restore. Nothing starts by itself until the owner says so: what the copy remembers may have
    /// happened again since, or be happening in the server it was copied from.
    public var isHeld = false

    public init() {}

    static let keptRuns = 500
}

/// One piece of work a teammate was given, from the request to its end. It is saved before the request is
/// answered, so work that was accepted is never lost to a restart.
public struct RunRecord: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable {
        /// Going on, or waiting on a card.
        case open
        case done
        case failed
        case stopped
        /// A step may have run and nobody can tell. It does not go on by itself.
        case blocked
    }

    public var id = UUID()
    public var agentID: UUID
    public var status = Status.open
    public var startedAt: Date
    public var endedAt: Date?
    public var routineID: UUID?
    /// A rehearsal stays one after a restart (ADR 0056).
    public var dryRun = false
    /// How many times a server that started picked it up again.
    public var restarts = 0
    public var note: String?

    /// Past this it is not picked up again: it may be what ends the server.
    static let mostRestarts = 5
}

/// What changed, in order, for a client to follow without asking for everything again. It says which thing
/// and how it stands, never what it says.
public struct Journal: Codable, Equatable, Sendable {
    public struct Event: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case message, card, run, job, removed, server }
        /// One more than the event before, for ever. A cursor is the last one seen.
        public let seq: Int
        public let at: Date
        public let kind: Kind
        public let agentID: UUID?
        public let subject: UUID?
        public let status: String?
    }

    public private(set) var events: [Event] = []
    public private(set) var next = 1

    static let kept = 5_000

    mutating func record(_ kind: Event.Kind, agent: UUID? = nil, subject: UUID? = nil, status: String? = nil, at date: Date) {
        events.append(Event(seq: next, at: date, kind: kind, agentID: agent, subject: subject, status: status))
        next += 1
        if events.count > Self.kept { events.removeFirst(events.count - Self.kept) }
    }

    /// What came after `cursor`. `gap` when some of it is no longer kept, or the cursor is from another
    /// journal: then the client has to read everything again.
    public func after(_ cursor: Int, limit: Int = 500) -> (events: [Event], gap: Bool) {
        let first = events.first?.seq ?? next
        let gap = cursor < first - 1 || cursor >= next
        return (Array(events.lazy.filter { gap || $0.seq > cursor }.prefix(max(limit, 1))), gap)
    }
}

/// How each message stood when it was last written down, to tell what changed since.
struct JournalStamps {
    private var stamps: [UUID: (agent: UUID, stamp: Int)] = [:]
    private var runs: [UUID: RunRecord.Status] = [:]

    init(_ state: AppState?) {
        guard let state else { return }
        for conversation in state.conversations {
            for message in conversation.messages { stamps[message.id] = (conversation.agentID, Self.stamp(message)) }
        }
        for run in state.server?.runs ?? [] { runs[run.id] = run.status }
    }

    private static func stamp(_ message: ChatMessage) -> Int {
        var hasher = Hasher()
        hasher.combine(message.content)
        hasher.combine(message.isError)
        hasher.combine(message.activity?.status.rawValue)
        hasher.combine(message.activity?.output)
        hasher.combine(message.activity?.remote?.fate)
        return hasher.finalize()
    }

    /// Adds to the journal what changed in `state` since the last time.
    mutating func note(_ state: inout AppState, at date: Date) {
        guard state.server != nil else { return }
        let before = stamps
        let now = Self(state)
        for conversation in state.conversations {
            for message in conversation.messages where before[message.id]?.stamp != now.stamps[message.id]?.stamp {
                state.server!.journal.record(
                    message.activity == nil ? .message : .card, agent: conversation.agentID, subject: message.id,
                    status: message.activity?.status.rawValue ?? (message.isError ? "error" : message.role.rawValue), at: date
                )
            }
        }
        for (id, old) in before.sorted(by: { $0.key.uuidString < $1.key.uuidString }) where now.stamps[id] == nil {
            state.server!.journal.record(.removed, agent: old.agent, subject: id, at: date)
        }
        for run in state.server!.runs where runs[run.id] != run.status {
            state.server!.journal.record(.run, agent: run.agentID, subject: run.id, status: run.status.rawValue, at: date)
        }
        self = now
    }
}
