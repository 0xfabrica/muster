import Foundation

/// A teammate in a remote workspace, as snapshots show it: nothing here connects to anything.
public enum RemoteDemo: String, CaseIterable, Sendable {
    case disconnected, connected, approval, command, search, failed, recovered, undecided
}

extension AppModel {
    /// Puts `agentID` in a made-up remote workspace, in the middle of what `scene` shows.
    public func showRemoteDemo(_ scene: RemoteDemo, on agentID: UUID, now: Date) {
        guard var workspace = try? RemoteWorkspace(
            id: UUID(uuidString: "5B0C0D0E-0000-4000-8000-000000000019")!, name: "Build box", root: "/workspace"
        ), let index = rest.agents.firstIndex(where: { $0.id == agentID }) else { return }
        workspace.endpoint = try? RemoteEndpoint(host: "build.example.com", port: 2222, user: "muster")
        workspace.hostKey = RemoteHostKey(line: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f")
        workspace.publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIB8eHRwbGhkYFxYVFBMSERAPDg0MCwoJCAcGBQQDAgEA muster-5b0c0d0e"
        state.remoteWorkspaces = [workspace]
        state.agents[index].destination = scene == .undecided ? .undecided : .remote(workspace.destination)
        remoteStatuses[workspace.id] = switch scene {
        case .disconnected, .undecided: nil
        case .failed: .lost(RemoteError.dropped.localizedDescription)
        default: .connected
        }

        func card(
            _ kind: Activity.Kind, _ subject: String, _ status: Activity.Status, _ fate: RemoteStep.Fate = .known,
            output: String? = nil, preview: String? = nil, reason: String? = nil, exit: Int32? = nil,
            details: [(String, String)] = []
        ) -> ChatMessage {
            var activity = Activity(kind: kind, subject: subject, reason: reason, status: status, output: output)
            activity.commandExitCode = exit
            activity.asked = true
            activity.remote = RemoteStep(
                id: UUID(), destination: workspace.destination, name: workspace.name, server: "build.example.com:2222",
                fingerprint: workspace.hostKey?.fingerprint, boot: nil, expiresAt: now.addingTimeInterval(600),
                subject: subject, preview: preview, fate: fate
            )
            activity.remote?.details = details.map { RemoteStep.Detail(label: $0.0, value: $0.1) }
            return ChatMessage(role: .assistant, content: "", createdAt: now, activity: activity)
        }
        let diff = """
        @@ -8,7 +8,9 @@
         def retry(invoice, tries=3):
             for attempt in range(tries):
        -        if charge(invoice):
        +        paid = charge(invoice)
        +        if paid:
                     return True
        -        time.sleep(1)
        +        time.sleep(2 ** attempt)
        +    log.warning("gave up on %s", invoice.id)
             return False
        """
        var messages = [ChatMessage(role: .user, content: "The invoice retries hammer the bank. Make them back off, and test it.", createdAt: now)]
        if scene != .disconnected, scene != .undecided {
            messages.append(card(.read, "billing/retry.py", .done, output: "24 lines"))
        }
        switch scene {
        case .disconnected, .connected, .undecided: break
        case .approval:
            messages.append(card(.edit, "billing/retry.py", .waiting, .notSent, preview: diff, reason: "waits longer after each failure, and says when it gives up",
                                 details: [("File", "“billing/retry.py”"), ("Replaces", "The version below")]))
        case .search:
            messages.append(card(.search, "sleep\\(1\\)", .waiting, .notSent, reason: "looks for other places that wait the same", details: [
                ("Pattern", "“sleep\\(1\\)”"), ("Folder", "“billing”"), ("Only files", "“*.py”"), ("Brings", "Each line and 2 around it"), ("At most", "100 lines"),
            ]))
        case .command:
            messages.append(card(.edit, "billing/retry.py", .done, output: "Edited at line 10.", preview: diff))
            messages.append(card(.command, "python3 -m pytest -q billing/", .waiting, .notSent, reason: "checks the change before I call it done",
                                 details: [("Ends after", "120 seconds")]))
        case .failed:
            messages.append(card(.edit, "billing/retry.py", .done, output: "Edited at line 10.", preview: diff))
            messages.append(card(.command, "python3 -m pytest -q billing/", .failed, .sent, output: RemoteStepError.unconfirmed.localizedDescription,
                                 details: [("Ends after", "120 seconds")]))
        case .recovered:
            messages.append(card(.edit, "billing/retry.py", .done, output: "Edited at line 10.", preview: diff))
            messages.append(card(.command, "python3 -m pytest -q billing/", .done, output: "6 passed in 0.41s\n", exit: 0))
            messages.append(ChatMessage(role: .assistant, content: "The retries now wait 1, 2 and 4 seconds, and the last failure is logged. 6 tests pass.", createdAt: now))
        }
        state.updateConversation(for: agentID) { $0.messages = messages }
    }
}
