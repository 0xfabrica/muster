import Foundation

/// One line about a teammate or a room, for whoever is working in another app: who needs them, who
/// is at it, who has answered.
public struct CrewUpdate: Identifiable, Equatable, Sendable {
    public enum State: Int, Sendable { case waiting, working, news, quiet }

    /// The teammate's, or the room's when it is a room talking.
    public let id: UUID
    /// Whose face it wears.
    public let agentID: UUID
    public let roomID: UUID?
    public let state: State
    public let title: String
    public let line: String
    /// When it asked, started or answered.
    public let since: Date?
}

extension AppModel {
    /// What the person would want to know without opening Muster, what needs them first. Quiet
    /// chats are listed only when nothing is happening, so there is still somewhere to go.
    public var crewUpdates: [CrewUpdate] {
        var updates: [CrewUpdate] = []
        var told: Set<UUID> = []
        for item in attentionItems where told.insert(item.agentID).inserted {
            guard let agent = agent(item.agentID) else { continue }
            updates.append(CrewUpdate(id: agent.id, agentID: agent.id, roomID: nil, state: .waiting,
                                      title: agent.name, line: item.detail, since: item.createdAt))
        }
        for agent in agents where isStreaming(agent.id) && told.insert(agent.id).inserted {
            let asked = messages(for: agent.id).last { $0.role == .user }?.createdAt
            updates.append(CrewUpdate(id: agent.id, agentID: agent.id, roomID: nil, state: .working,
                                      title: agent.name, line: step(of: agent.id), since: asked))
        }
        for room in roomList {
            guard let writers = roomWriters[room.id], let first = writers.first else { continue }
            let names = writers.compactMap { agent($0)?.name }
            updates.append(CrewUpdate(
                id: room.id, agentID: first, roomID: room.id, state: .working, title: room.name,
                line: names.count > 2 ? "\(names.count) teammates are writing" : "\(names.inWords) \(names.count == 1 ? "is" : "are") writing",
                since: room.messages.last { $0.role == .user }?.createdAt
            ))
        }
        for agent in agents where unreadCount(agent.id) > 0 && told.insert(agent.id).inserted {
            guard let reply = lastReply(of: agent.id) else { continue }
            updates.append(CrewUpdate(id: agent.id, agentID: agent.id, roomID: nil, state: .news,
                                      title: agent.name, line: reply.preview, since: reply.createdAt))
        }
        guard updates.isEmpty else { return updates }
        return agents.filter { !$0.isHidden }
            .compactMap { agent in lastReply(of: agent.id).map { (agent, $0) } }
            .sorted { $0.1.createdAt > $1.1.createdAt }
            .prefix(3)
            .map { agent, reply in
                CrewUpdate(id: agent.id, agentID: agent.id, roomID: nil, state: .quiet,
                           title: agent.name, line: reply.preview, since: reply.createdAt)
            }
    }

    /// What one teammate has for the person: its question, or its last reply. The chat left open in
    /// Muster counts as read, but with another app in front nobody was looking at it.
    public func crewUpdate(about agentID: UUID) -> CrewUpdate? {
        if let asks = crewUpdates.first(where: { $0.id == agentID && $0.state == .waiting }) { return asks }
        guard let agent = agent(agentID), let reply = lastReply(of: agentID) else { return nil }
        return CrewUpdate(id: agentID, agentID: agentID, roomID: nil, state: .news,
                          title: agent.name, line: reply.preview, since: reply.createdAt)
    }

    /// The last thing a teammate said in its chat, steps and errors aside.
    public func lastReply(of agentID: UUID) -> ChatMessage? {
        messages(for: agentID).last {
            $0.role == .assistant && !$0.isError && $0.activity == nil && $0.handoff == nil && $0.contextNote == nil
                && !$0.isBlank && !$0.preview.isEmpty
        }
    }

    /// The routine that runs next, with whose it is.
    public var nextRoutine: (routine: Routine, agent: Agent)? {
        rest.routines.filter(\.enabled).min { $0.nextRun < $1.nextRun }
            .flatMap { routine in agent(routine.agentID).map { (routine, $0) } }
    }

    /// The step a working teammate is on, in a few words.
    private func step(of agentID: UUID) -> String {
        guard let last = messages(for: agentID).last else { return "Thinking" }
        if let step = nowDoing(forReply: last.id) { return step }
        return last.role == .assistant && !last.content.isEmpty ? "Writing the answer" : "Thinking"
    }
}
