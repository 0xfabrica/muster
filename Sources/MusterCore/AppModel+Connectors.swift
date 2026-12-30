import Foundation

/// Connectors: adding them, starting their servers, and running their tools behind a card (ADR
/// 0009, ADR 0016).
extension AppModel {
    // MARK: Connectors

    public var connectors: [Connector] { rest.connectors }

    public func connector(_ id: UUID?) -> Connector? {
        guard let id else { return nil }
        return rest.connectors.first { $0.id == id }
    }

    public func status(of connectorID: UUID) -> ConnectorStatus {
        connectorStatus[connectorID] ?? .idle
    }

    public func tools(of connectorID: UUID) -> [MCPTool] {
        connectorTools[connectorID] ?? []
    }

    /// The connectors this teammate may use, in the order the crew lists them.
    public func connectors(of agent: Agent) -> [Connector] {
        agent.connectors.compactMap { connector($0.connectorID) }.filter(\.enabled)
    }

    /// Teammates allowed to use a connector, in crew order.
    public func teammates(using connectorID: UUID) -> [Agent] {
        rest.agents.filter { agent in agent.connectors.contains { $0.connectorID == connectorID } }
    }

    /// Gives or takes a connector from exactly these teammates. Those who keep it keep their
    /// read-only trust; those who get it start without.
    public func setTeammates(_ agentIDs: Set<UUID>, using connectorID: UUID) {
        for index in rest.agents.indices {
            let has = rest.agents[index].connectors.contains { $0.connectorID == connectorID }
            let wants = agentIDs.contains(rest.agents[index].id)
            if wants && !has {
                state.agents[index].connectors.append(AgentConnector(connectorID: connectorID))
            } else if !wants && has {
                state.agents[index].connectors.removeAll { $0.connectorID == connectorID }
            }
        }
        save()
    }

    @discardableResult
    public func addConnector(_ connector: Connector) -> Connector {
        state.connectors.append(connector)
        connectorStatus[connector.id] = .idle
        save()
        return connector
    }

    public func updateConnector(_ connector: Connector) {
        guard let index = rest.connectors.firstIndex(where: { $0.id == connector.id }) else { return }
        let previous = rest.connectors[index]
        // A value for a field that no longer exists should not stay in the Keychain.
        for field in previous.fields
        where !connector.fields.contains(where: { $0.id == field.id && $0.kind == field.kind }) {
            try? rememberSecret(nil, for: Connector.secretKey(connectorID: connector.id, field: field))
        }
        state.connectors[index] = connector
        if previous.transport != connector.transport
            || previous.fields != connector.fields
            || previous.enabled != connector.enabled {
            stopConnector(connector.id)
        }
        save()
    }

    public func deleteConnector(_ id: UUID) {
        if let connector = connector(id) {
            for field in connector.fields {
                try? rememberSecret(nil, for: Connector.secretKey(connectorID: id, field: field))
            }
        }
        try? rememberSecret(nil, for: Connector.tokensKey(connectorID: id))
        stopConnector(id)
        connectorStatus[id] = nil
        state.connectors.removeAll { $0.id == id }
        for index in rest.agents.indices {
            state.agents[index].connectors.removeAll { $0.connectorID == id }
        }
        save()
    }

    /// A short, readable form for the approval card.
    static func readableArguments(_ text: String) -> String? {
        let value = argumentsValue(text)
        guard let object = value.objectValue, !object.isEmpty else { return nil }
        let pretty = MCPClient.pretty(value)
        guard !pretty.isEmpty else { return nil }
        return pretty.count > 1_600 ? String(pretty.prefix(1_600)) + "\n… (cut)" : pretty
    }

    /// The arguments as MCP expects them: one JSON object.
    private static func argumentsValue(_ text: String) -> JSONValue {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let value = try? JSONDecoder().decode(JSONValue.self, from: Data(trimmed.utf8))
        else { return .object([:]) }
        return value.objectValue == nil ? .object(["value": value]) : value
    }

    /// Runs one connector tool, with the same approval card as everything else that reaches out.
    func useConnector(_ reference: ConnectorToolRef, call: ToolCall, as agent: Agent) async -> String {
        guard let connector = connector(reference.connectorID),
              let client = connectorClients[reference.connectorID]
        else {
            return "\(reference.connectorName) is not running. Ask \(userName) to test it in Settings."
        }
        // Trust is read now, not at the start of the turn, so revoking it takes effect at once.
        let current = self.agent(agent.id) ?? agent
        let access = current.connectors.first { $0.connectorID == reference.connectorID }
        let needsApproval = ConnectorTools.needsApproval(
            isReadOnly: reference.isReadOnly,
            isDestructive: reference.isDestructive,
            allowsReadOnly: access?.allowsReadOnly == true,
            // A connector lent for one message is not the teammate's own: it always asks.
            fullAccess: current.fullAccess && access != nil
        )
        guard let card = await showCard(Activity(
            kind: .connector,
            subject: reference.toolName,
            app: reference.connectorName,
            arguments: Self.readableArguments(call.arguments)
        ), to: agent.id, asking: needsApproval) else { return saidNo }

        do {
            let result = try await client.callTool(
                reference.toolName, arguments: Self.argumentsValue(call.arguments)
            )
            settle(card.id, of: agent.id, result.isError ? .failed : .done, output: ToolOutput.forCard(result.text))
            if result.isError { return "\(connector.name) reported an error: \(result.text)" }
            return result.text + keepMedia(result.media, from: reference.toolName, card: card.id, for: agent.id)
        } catch is CancellationError {
            settle(card.id, of: agent.id, .failed, output: "Stopped.")
            return "Stopped."
        } catch {
            let problem = redacted(error.localizedDescription, connector: connector)
            dropConnectorClient(reference.connectorID, problem: problem)
            settle(card.id, of: agent.id, .failed, output: problem)
            return "\(connector.name) failed: \(problem). Ask \(userName) to check it in Settings."
        }
    }

    /// The tools this turn gets from the teammate's connected apps, plus what failed.
    func toolset(for agent: Agent, lent: Set<UUID> = []) async -> ConnectorToolset {
        var assigned = agent.connectors.compactMap { access -> Connector? in
            guard let connector = connector(access.connectorID), connector.enabled else { return nil }
            return connector
        }
        let borrowed = lent.compactMap { id in connector(id) }.filter { connector in
            connector.enabled && !assigned.contains { $0.id == connector.id }
        }
        assigned += borrowed
        guard !assigned.isEmpty else { return .empty }

        var ready: [(connector: Connector, tools: [MCPTool])] = []
        var notes: [String] = []
        for connector in assigned {
            do {
                _ = try await startedClient(for: connector)
                ready.append((connector, connectorTools[connector.id] ?? []))
            } catch is CancellationError {
                return .empty
            } catch {
                // The detail helps the model tell the person what to fix; server stderr is capped
                // and the connector's own secrets are taken out of it here.
                let problem = redacted(error.localizedDescription, connector: connector)
                diagnostics.record(.connector, "\(connector.name): \(problem)", at: clock())
                notes.append(
                    "\(connector.name) is on your list but could not start (\(problem)), "
                    + "so tell \(userName) instead of pretending it worked."
                )
            }
        }
        for connector in borrowed where ready.contains(where: { $0.connector.id == connector.id }) {
            notes.append("\(connector.name) is lent to you for this message by \(userName); every call still asks first.")
        }
        return ConnectorTools.build(assigned: ready, notes: notes)
    }

    /// Removes this connector's own secret values from text that will reach the model, a card,
    /// diagnostics or a bug report. A server that prints its environment must not leak its key.
    func redacted(_ text: String, connector: Connector) -> String {
        var text = text
        var secrets = Array(values(for: connector).values)
        if let tokens = storedTokens(connector.id) {
            secrets.append(tokens.accessToken)
            if let refresh = tokens.refreshToken { secrets.append(refresh) }
            if let clientSecret = tokens.clientSecret { secrets.append(clientSecret) }
        }
        for secret in secrets where secret.count >= 4 {
            text = text.replacingOccurrences(of: secret, with: "•••")
        }
        return text
    }

    func values(for connector: Connector) -> [String: String] {
        var values: [String: String] = [:]
        for field in connector.fields {
            let value = (cachedSecret(Connector.secretKey(connectorID: connector.id, field: field)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { values[field.id] = value }
        }
        return values
    }

    /// Called when the app quits: child servers must not outlive it.
    public func shutdownConnectors() {
        for id in Set(connectorClients.keys).union(connectorStarts) {
            connectorGenerations[id, default: 0] += 1
        }
        for client in connectorClients.values { client.terminate() }
        connectorClients.removeAll()
        connectorStarts.removeAll()
        connectorTools.removeAll()
        for id in connectorStatus.keys { connectorStatus[id] = .idle }
    }

    /// A connector that failed a call is dropped so the next turn starts it fresh.
    private func dropConnectorClient(_ id: UUID, problem: String) {
        if let client = connectorClients.removeValue(forKey: id) {
            client.terminate()
            Task { await client.close() }
        }
        connectorTools[id] = nil
        // What the server said may quote its own environment; keep its secrets out of the UI,
        // diagnostics and the bug report.
        let clean = connector(id).map { redacted(problem, connector: $0) } ?? problem
        connectorProblems[id] = clean
        connectorStatus[id] = .failed(clean)
    }

    /// Stops one connector's process. The next turn starts it again.
    public func stopConnector(_ id: UUID) {
        connectorGenerations[id, default: 0] += 1
        if let client = connectorClients.removeValue(forKey: id) {
            // terminate() is the part that must happen now; close() lets a pending call fail
            // instead of waiting out its timeout.
            client.terminate()
            Task { await client.close() }
        }
        connectorTools[id] = nil
        connectorProblems[id] = nil
        connectorStatus[id] = .idle
    }

    /// The connector process for one server, shared by the whole crew and started on first use.
    private func startedClient(for connector: Connector) async throws -> any MCPClientProtocol {
        if let existing = connectorClients[connector.id] { return existing }
        if connectorStarts.contains(connector.id) {
            // Another teammate is starting it; wait for that instead of spawning a second one.
            for _ in 0..<600 {
                if let existing = connectorClients[connector.id] { return existing }
                if let problem = connectorProblems[connector.id] { throw MCPError.transport(problem) }
                // The other start ended without a client (stopped, removed or failed quietly).
                if !connectorStarts.contains(connector.id) {
                    throw MCPError.transport("\(connector.name) stopped starting.")
                }
                if Task.isCancelled { throw CancellationError() }
                try? await Task.sleep(for: .milliseconds(50))
            }
            throw MCPError.timeout("\(connector.name) is taking too long to start.")
        }
        guard connector.enabled else {
            throw MCPError.transport("\(connector.name) is turned off.")
        }
        let generation = connectorGenerations[connector.id] ?? 0
        connectorStarts.insert(connector.id)
        connectorStatus[connector.id] = .connecting
        defer { connectorStarts.remove(connector.id) }

        var values = values(for: connector)
        if connector.signIn {
            guard let token = await accessToken(for: connector) else {
                let problem = "Connect \(connector.name) first: it signs in through your browser."
                connectorProblems[connector.id] = problem
                connectorStatus[connector.id] = .failed(problem)
                throw MCPError.transport(problem)
            }
            values[Connector.accessTokenValue] = token
        }
        if let missing = connector.fields.first(where: { $0.required && values[$0.id] == nil }) {
            let problem = "\(connector.name) needs \(missing.label) in Settings."
            connectorProblems[connector.id] = problem
            connectorStatus[connector.id] = .failed(problem)
            throw MCPError.transport(problem)
        }

        let client = makeConnectorClient(connector, values)
        do {
            try await client.connect()
            let tools = try await client.listTools()
            // The person may have removed, disabled or edited the connector while it started.
            guard connectorGenerations[connector.id] ?? 0 == generation,
                  let current = self.connector(connector.id), current.enabled
            else {
                client.terminate()
                connectorStatus[connector.id] = .idle
                throw CancellationError()
            }
            connectorClients[connector.id] = client
            connectorTools[connector.id] = tools
            connectorProblems[connector.id] = nil
            connectorStatus[connector.id] = .ready(toolCount: tools.count)
            return client
        } catch {
            client.terminate()
            if error is CancellationError {
                connectorStatus[connector.id] = .idle
                throw error
            }
            connectorProblems[connector.id] = redacted(error.localizedDescription, connector: connector)
            connectorStatus[connector.id] = .failed(redacted(error.localizedDescription, connector: connector))
            throw error
        }
    }

    /// Starts the connector and lists its tools. Returns nil when it worked, or the problem.
    public func testConnector(_ id: UUID) async -> String? {
        guard let connector = connector(id) else { return "That connector is gone." }
        stopConnector(id)
        do {
            _ = try await startedClient(for: connector)
            return nil
        } catch {
            return redacted(error.localizedDescription, connector: connector)
        }
    }

    public func setConnectorValue(_ value: String?, for connectorID: UUID, field: ConnectorField) throws {
        let cleaned = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        try rememberSecret(cleaned.isEmpty ? nil : cleaned, for: Connector.secretKey(connectorID: connectorID, field: field))
        // The next start reads the new value.
        stopConnector(connectorID)
    }

    public func connectorValue(for connectorID: UUID, field: ConnectorField) -> String {
        cachedSecret(Connector.secretKey(connectorID: connectorID, field: field)) ?? ""
    }
}
