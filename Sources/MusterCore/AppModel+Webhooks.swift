import Foundation

/// Routines reachable from a private local webhook (ADR 0069). The listener binds 127.0.0.1 only;
/// every routine has its own random token in the Keychain and only the id in the state file.
extension AppModel {
    static let webhookPayloadLimit = 8_000

    nonisolated static func webhookTokenKey(_ id: UUID) -> String {
        "routine-webhook-" + id.uuidString.lowercased()
    }

    /// The address that runs this routine now, when its webhook and the listener are on.
    public func routineWebhookURL(for routineID: UUID) -> URL? {
        guard webhookServer != nil,
              let routine = rest.routines.first(where: { $0.id == routineID }),
              let id = routine.webhookID,
              let token = secrets.secret(for: Self.webhookTokenKey(id)),
              let port = rest.webhookPort, port != 0
        else { return nil }
        return URL(string: "http://127.0.0.1:\(port)/hook/\(token)")
    }

    /// Switches the routine's webhook on or off. On: makes its secret id and the listener if they
    /// do not exist yet, then awaits the listener so the URL is ready for the UI to show. Off:
    /// forgets the secret and stops the listener when no routine has a webhook left.
    public func setRoutineWebhook(_ on: Bool, for routineID: UUID) async {
        guard let index = rest.routines.firstIndex(where: { $0.id == routineID }) else { return }
        if on {
            if state.routines[index].webhookID == nil {
                state.routines[index].webhookID = UUID()
            }
            guard let id = state.routines[index].webhookID else { return }
            let key = Self.webhookTokenKey(id)
            if secrets.secret(for: key) == nil {
                let token = (UUID().uuidString + UUID().uuidString)
                    .replacingOccurrences(of: "-", with: "").lowercased()
                try? secrets.setSecret(token, for: key)
            }
            // After a port that could not be used, any free one: every webhook gets a new address.
            if state.webhookPort == nil || webhookProblem != nil { state.webhookPort = 0 }
            save()
            await startRoutineWebhooks()
        } else {
            forgetWebhook(of: state.routines[index])
            state.routines[index].webhookID = nil
            stopRoutineWebhooksIfUnused()
            save()
        }
    }

    /// Starts the loopback listener when it is not up yet and some routine has a webhook. Safe to
    /// call again after a failure or at launch.
    public func startRoutineWebhooks() async {
        guard webhookServer == nil, let port = rest.webhookPort,
              rest.routines.contains(where: { $0.webhookID != nil })
        else { return }
        do {
            let server = try await WebhookServer.start(port: port) { [weak self] method, path, body in
                await MainActor.run {
                    self?.receiveWebhook(method: method, path: path, body: body)
                        ?? WebhookReply(status: 404, text: "Not here.")
                }
            }
            webhookServer = server
            webhookProblem = nil
            if port != server.port {
                state.webhookPort = server.port
                save()
            }
        } catch {
            webhookProblem = "Another app is using the webhook port. Turn this webhook off and on for a new one; every routine's webhook address changes with it."
        }
    }

    /// One request: match its secret to a routine, start that routine now with the payload as
    /// untrusted data, and answer with a short status. Never logs the token or payload.
    func receiveWebhook(method: String, path: String, body: String) -> WebhookReply {
        guard method == "POST" || method == "GET" else {
            return WebhookReply(status: 405, text: "Use POST.")
        }
        guard path.hasPrefix("/hook/") else { return WebhookReply(status: 404, text: "Not here.") }
        let token = String(path.dropFirst("/hook/".count))
        guard !token.isEmpty else { return WebhookReply(status: 404, text: "Not here.") }
        guard let routine = rest.routines.first(where: { routine in
            guard let id = routine.webhookID else { return false }
            return secrets.secret(for: Self.webhookTokenKey(id)) == token
        }) else { return WebhookReply(status: 404, text: "Not here.") }
        guard routine.enabled else { return WebhookReply(status: 409, text: "This routine is paused.") }
        guard !isStreaming(routine.agentID) else {
            return WebhookReply(status: 409, text: "The teammate is busy; try again.")
        }
        guard run(routine, at: clock(), reschedule: false, trigger: body) else {
            return WebhookReply(status: 409, text: "Could not start this routine.")
        }
        return WebhookReply(status: 202, text: "Started \(routine.title).")
    }

    /// Removes the secret of a routine that is going away or losing its webhook.
    func forgetWebhook(of routine: Routine) {
        guard let id = routine.webhookID else { return }
        try? secrets.setSecret(nil, for: Self.webhookTokenKey(id))
    }

    /// The listener stops with the last routine that used it, in the same way as deleting one.
    func stopRoutineWebhooksIfUnused() {
        guard !state.routines.contains(where: { $0.webhookID != nil }) else { return }
        webhookServer?.stop()
        webhookServer = nil
        state.webhookPort = nil
        webhookProblem = nil
    }
}
