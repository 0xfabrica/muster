import Foundation

/// Storage and checkpoints: what Muster keeps on this Mac, clearing it, and putting a file back
/// (ADR 0041).
extension AppModel {
    // MARK: Storage

    /// What Muster keeps on this Mac, measured off the main actor.
    public func measureStorage() async -> StorageReport {
        let stateFile = store.fileURL
        let teammates = Set(rest.agents.map(\.id))
        return await Task.detached(priority: .utility) {
            StorageReport.measure(folder: stateFile.deletingLastPathComponent(), stateFile: stateFile, teammates: teammates)
        }.value
    }

    /// Each teammate's chat, as many bytes as it takes in the state file.
    public func chatBytes() -> [UUID: Int64] {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var bytes: [UUID: Int64] = [:]
        for conversation in rest.conversations {
            bytes[conversation.agentID] = Int64((try? encoder.encode(conversation))?.count ?? 0)
        }
        return bytes
    }

    /// Clears a part Storage offers to clear. Copies for Restore take their Restore buttons with
    /// them; the newest backup stays; a teammate at work keeps its saved output until it is done.
    public func clearStorage(_ part: StorageReport.Part) {
        let folder = store.fileURL.deletingLastPathComponent()
        switch part {
        case .outputs:
            clear(folder.appendingPathComponent("Spill")) {
                !streamingAgentIDs.contains($0) && !jobs.jobs(for: $0).contains(where: \.isRunning)
            }
        case .restorePoints:
            clear(checkpoints.root) { _ in true }
            restorable = checkpoints.messageIDs()
        case .backups:
            store.clearOldBackups()
        case .conversations, .workspaces, .skills, .tools, .other:
            return
        }
    }

    /// Removes the folders, output and copies of teammates no longer in the crew.
    public func clearLeftBehind() {
        let folder = store.fileURL.deletingLastPathComponent()
        let crew = Set(rest.agents.map(\.id))
        for part in StorageReport.Part.allCases where part.perTeammate {
            guard let name = part.folderName else { continue }
            clear(folder.appendingPathComponent(name)) { !crew.contains($0) }
        }
    }

    /// Removes each teammate's folder under `parent` that `taking` lets go.
    func clear(_ parent: URL, taking: (UUID) -> Bool) {
        for child in (try? FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)) ?? [] {
            guard let id = UUID(uuidString: child.lastPathComponent), taking(id) else { continue }
            try? FileManager.default.removeItem(at: child)
        }
    }

    // MARK: Checkpoints

    var checkpoints: CheckpointStore {
        CheckpointStore(root: store.fileURL.deletingLastPathComponent().appendingPathComponent("Checkpoints", isDirectory: true))
    }

    /// The person's Restore on a write or edit card: the file goes back as it was before that
    /// step, and a line says so. The line can itself be undone. There is no tool for this: it is
    /// the person's undo, not the teammate's.
    public func restore(_ messageID: UUID, of agentID: UUID) {
        defer {
            restorable = checkpoints.messageIDs()
            save()
        }
        guard let checkpoint = checkpoints.checkpoint(for: messageID, agentID: agentID) else { return }
        if checkpoint.destination != nil {
            restoreThere(checkpoint, card: messageID, of: agentID)
            return
        }
        let lineID = UUID()
        do {
            guard let space = localWorkspace(for: agentID) else { throw DestinationError.localFiles }
            let restored = try checkpoints.restore(
                checkpoint.id, agentID: agentID, in: space, undoMessageID: lineID, now: clock()
            )
            var line = Activity(
                kind: .write, subject: restored.path, status: .done,
                output: restored.changedSince ? "It had changed since that step; those later changes were replaced too." : nil
            )
            line.restoredFrom = messageID
            line.checkpointed = true
            append(ChatMessage(id: lineID, role: .assistant, content: "", createdAt: clock(), activity: line), to: agentID)
        } catch {
            append(ChatMessage(
                role: .assistant, content: "Could not restore \(checkpoint.path): \(error.localizedDescription)",
                createdAt: clock(), isError: true
            ), to: agentID)
        }
    }
}
