import Foundation

/// An approval card that was still waiting when Muster quit (ADR 0064). The card stays waiting on
/// the next launch instead of becoming "Interrupted". When the person answers it, the note in
/// `AppModel.restartNotes` asks the model to issue the same call again; the saved card is its yes.
public struct PendingApprovalRecord: Codable, Equatable, Sendable {
    /// The card's message id: the same id the person answers after the relaunch.
    public var id: UUID
    public var agentID: UUID
    /// The tool call the awaiting step was about to perform, exactly as the model wrote it.
    public var call: ToolCall
    public var createdAt: Date
    /// Set only while a yes is queued behind another answer. Older files omit it.
    var queuedAt: Date?
    /// Where the call was going to run: the yes is for there and nowhere else (ADR 0075).
    public var destination: Destination
    /// On this Mac, the folder the teammate worked in when it asked. Nil in a remote workspace,
    /// whose root is part of the destination, and in records saved before it was kept.
    var folder: String?
    /// On a server, the step itself as it was shown. A yes does exactly this, so nothing is asked of the model
    /// again (ADR 0078). A Mac never saves one.
    var step: PreparedStep?

    init(
        id: UUID, agentID: UUID, call: ToolCall, createdAt: Date = .now, destination: Destination = .local,
        folder: String? = nil
    ) {
        self.id = id
        self.agentID = agentID
        self.call = call
        self.createdAt = createdAt
        self.destination = destination
        self.folder = folder
    }

    private enum CodingKeys: String, CodingKey { case id, agentID, call, createdAt, queuedAt, destination, folder, step }

    /// Records saved before there were destinations are for this Mac.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        agentID = try container.decode(UUID.self, forKey: .agentID)
        call = try container.decode(ToolCall.self, forKey: .call)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        queuedAt = try container.decodeIfPresent(Date.self, forKey: .queuedAt)
        destination = try container.decodeDestination(forKey: .destination)
        folder = try container.decodeIfPresent(String.self, forKey: .folder)
        step = try container.decodeIfPresent(PreparedStep.self, forKey: .step)
    }

    /// The same tool and the same arguments (canonical JSON, so key order does not matter). A yes
    /// for one call never becomes a yes for a different one.
    public func approves(_ call: ToolCall) -> Bool {
        call.name == self.call.name
            && RepeatTracker.key(name: call.name, arguments: call.arguments)
                == RepeatTracker.key(name: self.call.name, arguments: self.call.arguments)
    }
}
