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

    public init(id: UUID, agentID: UUID, call: ToolCall, createdAt: Date = .now) {
        self.id = id
        self.agentID = agentID
        self.call = call
        self.createdAt = createdAt
    }

    /// The same tool and the same arguments (canonical JSON, so key order does not matter). A yes
    /// for one call never becomes a yes for a different one.
    public func approves(_ call: ToolCall) -> Bool {
        call.name == self.call.name
            && RepeatTracker.key(name: call.name, arguments: call.arguments)
                == RepeatTracker.key(name: self.call.name, arguments: self.call.arguments)
    }
}
