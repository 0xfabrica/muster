import Foundation

/// Daytona credentials and remote computers. Credentials stay in Keychain; only non-secret
/// computer metadata is part of the normal app state file.
extension AppModel {
    public var hasDaytonaAPIKey: Bool { !(cachedSecret(DaytonaClient.apiKeyName) ?? "").isEmpty }
    public var daytonaComputers: [DaytonaComputer] { rest.daytonaComputers }

    public func saveDaytonaAPIKey(_ value: String) throws {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw DaytonaError.invalidResponse }
        try rememberSecret(key, for: DaytonaClient.apiKeyName)
        daytonaAccessTokens.removeAll()
    }

    public func removeDaytonaAPIKey() {
        try? rememberSecret(nil, for: DaytonaClient.apiKeyName)
        daytonaAccessTokens.removeAll()
    }

    public func fetchDaytonaCatalog() async throws -> DaytonaCatalog {
        guard let key = cachedSecret(DaytonaClient.apiKeyName), !key.isEmpty else {
            throw DaytonaError.http(401, "Add a Daytona API key in Settings first.")
        }
        return try await DaytonaClient(apiKey: key).catalog()
    }

    /// Returns a screen only for the computer assigned to this teammate.
    public func daytonaScreenshot(for agentID: UUID) async throws -> Data {
        guard let computer = rest.daytonaComputers.first(where: { $0.agentID == agentID }) else {
            throw DaytonaError.computerUnavailable
        }
        guard let client = daytonaClient() else {
            throw DaytonaError.http(401, "Add a Daytona API key in Settings first.")
        }
        var current = computer
        let remote = try await client.sandbox(id: computer.sandboxID, at: computer.apiBaseURL)
        current.status = remote.status
        current.toolboxURL = remote.toolboxProxyUrl
        rememberDaytonaAccessToken(from: remote)
        saveDaytonaComputer(current)
        guard current.status.lowercased() == "running" else {
            throw DaytonaError.sandboxNotReady(current.status)
        }
        let accessToken = try await sandboxAccessToken(for: current, operations: ["desktop"])
        do {
            return try await client.screenshot(in: current, accessToken: accessToken)
        } catch let DaytonaError.http(401, detail) where detail.hasPrefix("sandbox-access-token|") || detail.hasPrefix("sandbox-toolbox|") {
            clearDaytonaAccessTokens(for: current.sandboxID)
            let freshToken = try await sandboxAccessToken(for: current, operations: ["desktop"])
            return try await client.screenshot(in: current, accessToken: freshToken)
        }
    }

    func daytonaClient() -> DaytonaClient? {
        guard let key = cachedSecret(DaytonaClient.apiKeyName), !key.isEmpty else { return nil }
        return DaytonaClient(apiKey: key)
    }

    func sandboxAccessToken(for computer: DaytonaComputer, operations: [String]) async throws -> String {
        let key = Self.daytonaTokenCacheKey(sandboxID: computer.sandboxID, operations: operations)
        let required = Set(operations)
        for candidate in [daytonaAccessTokens[key], daytonaAccessTokens[computer.sandboxID]].compactMap({ $0 }) {
            if candidate.expiresAt.timeIntervalSince(clock()) > 60, required.isSubset(of: Set(candidate.operations)) {
                return candidate.accessToken
            }
        }
        guard let client = daytonaClient() else {
            throw DaytonaError.http(401, "Add your Daytona API key in Settings first.")
        }
        let token = try await client.sandboxAccessToken(for: computer, operations: operations)
        daytonaAccessTokens[key] = token
        return token.accessToken
    }

    func clearDaytonaAccessTokens(for sandboxID: String) {
        let prefix = sandboxID + "|"
        daytonaAccessTokens = daytonaAccessTokens.filter { key, _ in
            key != sandboxID && !key.hasPrefix(prefix)
        }
    }

    private static func daytonaTokenCacheKey(sandboxID: String, operations: [String]) -> String {
        "\(sandboxID)|\(operations.sorted().joined(separator: ","))"
    }

    func rememberDaytonaAccessToken(from result: DaytonaCreateResult) {
        guard let accessToken = result.accessToken else { return }
        let expiresAt = result.accessTokenExpiresAt ?? clock().addingTimeInterval(3_600)
        daytonaAccessTokens[result.id] = DaytonaAccessToken(
            accessToken: accessToken,
            expiresAt: expiresAt,
            operations: ["toolbox:exec", "desktop"]
        )
    }

    func saveDaytonaComputer(_ computer: DaytonaComputer) {
        if let index = rest.daytonaComputers.firstIndex(where: { $0.sandboxID == computer.sandboxID }) {
            state.daytonaComputers[index] = computer
        } else {
            state.daytonaComputers.append(computer)
        }
        save()
    }

    func removeDaytonaComputer(_ id: String) {
        state.daytonaComputers.removeAll { $0.sandboxID == id }
        clearDaytonaAccessTokens(for: id)
        save()
    }
}
