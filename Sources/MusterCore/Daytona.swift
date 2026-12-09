import Foundation

/// The Daytona cloud computer's operating system. GPU is intentionally absent until Daytona v2
/// exposes a create API for GPU sandboxes.
public enum DaytonaPlatform: String, Codable, CaseIterable, Sendable {
    case linux
    case macOS
}

/// One remote computer assigned to one teammate. Its files are separate from the local Workspace.
public struct DaytonaComputer: Codable, Equatable, Identifiable, Sendable {
    public var sandboxID: String
    public var agentID: UUID
    public var name: String
    public var platform: DaytonaPlatform
    public var status: String
    public var regionID: String
    public var apiBaseURL: URL
    public var toolboxURL: URL
    public var createdAt: Date
    public var reservationID: String?

    public var id: String { sandboxID }

    public init(
        sandboxID: String, agentID: UUID, name: String, platform: DaytonaPlatform, status: String = "pending", regionID: String,
        apiBaseURL: URL, toolboxURL: URL, createdAt: Date, reservationID: String? = nil
    ) {
        self.sandboxID = sandboxID
        self.agentID = agentID
        self.name = name
        self.platform = platform
        self.status = status
        self.regionID = regionID
        self.apiBaseURL = apiBaseURL
        self.toolboxURL = toolboxURL
        self.createdAt = createdAt
        self.reservationID = reservationID
    }
}

public struct DaytonaCPUCatalog: Decodable, Sendable {
    public struct Region: Decodable, Sendable {
        public let id: String
        public let defaultArch: String
        public let defaultType: String?
    }

    public struct CPUType: Decodable, Sendable, Identifiable {
        public let id: String
        public let name: String
        public let cpuArch: String
        public let tier: Int
        public let available: Bool
        public let exactRegionIds: [String]
        public let fallbackRegionIds: [String]
    }

    public let regions: [Region]
    public let cpuTypes: [CPUType]
    public let arches: [CPUArch]

    public struct CPUArch: Decodable, Sendable, Identifiable {
        public let id: String
        public let available: Bool
        public let regionIds: [String]
    }
}

public struct DaytonaMacCatalog: Decodable, Sendable {
    public struct Region: Decodable, Sendable, Identifiable {
        public let id: String
        public let defaultModel: String
        public let models: [ModelOffer]
    }

    public struct ModelOffer: Decodable, Sendable, Identifiable {
        public let available: Int
        public let model: Model
        public let price: Price?

        public var id: String { model.id }
    }

    public struct Model: Decodable, Sendable, Identifiable {
        public struct Size: Decodable, Sendable {
            public let cpu: Int
            public let memory: Int
            public let disk: Int
        }

        public let id: String
        public let name: String
        public let cores: Int
        public let memoryMib: Int
        public let diskMib: Int
        public let sandboxDiskMib: Int
        public let maxSandboxes: Int
        public let defaultSize: Size?
    }

    public struct Price: Decodable, Sendable {
        public let centsPerHour: Double
        public let periodCents: Int64
        public let currency: String
        public let periodSeconds: Int64

        public var periodDescription: String {
            let hours = Double(periodSeconds) / 3_600
            return String(format: "%.0f hours", hours)
        }

        public var periodPrice: String {
            Self.formatted(Double(periodCents), currency: currency)
        }

        public var hourlyPrice: String {
            Self.formatted(centsPerHour, currency: currency)
        }

        private static func formatted(_ cents: Double, currency: String) -> String {
            let formatter = NumberFormatter()
            formatter.numberStyle = .currency
            formatter.currencyCode = currency.uppercased()
            formatter.maximumFractionDigits = 2
            return formatter.string(from: NSNumber(value: cents / 100)) ?? "\(currency.uppercased()) \(cents / 100)"
        }
    }

    public let regions: [Region]
}

public struct DaytonaCatalog: Sendable {
    public let cpu: DaytonaCPUCatalog
    public let mac: DaytonaMacCatalog?
    public let macAPIBaseURL: URL?
    public let macAvailabilityMessage: String?
}

private struct DaytonaRegionList: Decodable {
    struct Region: Decodable {
        let id: String
        let apiBaseUrl: String?
    }

    let regions: [Region]
}

public struct DaytonaCreateResult: Decodable, Sendable {
    public let id: String
    public let name: String
    public let status: String
    public let toolboxProxyUrl: URL
    public let accessToken: String?
    public let accessTokenExpiresAt: Date?
    public let reservationId: String?
}

public struct DaytonaCommandResult: Sendable, Equatable {
    public let processID: String
    public let output: String
    public let exitCode: Int?
    public let isRunning: Bool
}

public struct DaytonaAccessToken: Decodable, Sendable {
    public let accessToken: String
    public let expiresAt: Date
    public let operations: [String]
}

private struct DaytonaScreenshot: Decodable {
    let screenshot: String
}

public enum DaytonaError: LocalizedError, Equatable {
    case invalidURL
    case invalidResponse
    case macEndpointUnavailable
    case computerUnavailable
    case sandboxNotReady(String)
    case http(Int, String)
    case unsupportedPlatform

    public var errorDescription: String? {
        switch self {
        case .invalidURL: return "Daytona returned an invalid computer address."
        case .invalidResponse: return "Daytona returned a response Muster could not read."
        case .macEndpointUnavailable: return "Daytona did not publish a valid macOS API endpoint for this project."
        case .computerUnavailable: return "This teammate does not have an available Daytona computer."
        case let .sandboxNotReady(status): return "Daytona reports this computer as \(status). The screen will be available once it is running."
        case let .http(401, detail) where detail.hasPrefix("sandbox-access-token|"):
            let reason = String(detail.dropFirst("sandbox-access-token|".count))
            return "Daytona rejected the sandbox access-token request (401): \(reason). The computer can remain; it does not need to be recreated."
        case let .http(401, detail) where detail.hasPrefix("sandbox-toolbox|"):
            let reason = String(detail.dropFirst("sandbox-toolbox|".count))
            return "Daytona's sandbox toolbox rejected the request (401): \(reason). Try again; the computer does not need to be recreated."
        case .http(401, _):
            return "Daytona rejected the saved project API key (401). Open Daytona Dashboard → Project API keys → Create API Key (Full Access or Sandboxes), then paste the key in Settings. The computer itself can remain; it does not need to be recreated."
        case .http(403, _):
            return "Daytona accepted this API key but denied access (403). Check that its project includes the required sandbox permissions."
        case let .http(status, reason): return "Daytona answered \(status): \(reason)"
        case .unsupportedPlatform: return "This Daytona computer type is not available through its current API."
        }
    }
}

/// A narrow Swift client for Daytona's documented control and toolbox APIs.
public struct DaytonaClient: Sendable {
    public static let apiKeyName = "daytona.api-key"
    public static let linuxBaseURL = URL(string: "https://api.daytona.com")!

    /// Daytona sandbox names are slugs, not display names. Prefix our generated names so they
    /// cannot begin with one of the provider's reserved prefixes.
    public static func sandboxName(from displayName: String) -> String {
        let folded = displayName.folding(
            options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")
        ).lowercased()
        var slug = ""
        var lastWasSeparator = false
        for scalar in folded.unicodeScalars {
            let value = scalar.value
            let isASCIIAlphaNumeric = (48...57).contains(value) || (97...122).contains(value)
            if isASCIIAlphaNumeric || value == 46 || value == 95 || value == 45 {
                slug.unicodeScalars.append(scalar)
                lastWasSeparator = false
            } else if !lastWasSeparator {
                slug.append("-")
                lastWasSeparator = true
            }
        }
        let edges = CharacterSet(charactersIn: ".-_-")
        slug = slug.trimmingCharacters(in: edges)
        slug = String(slug.prefix(118)).trimmingCharacters(in: edges)
        return slug.isEmpty ? "muster-teammate-computer" : "muster-\(slug)"
    }
    public static let macOSRegion = "macos-1"

    private let apiKey: String
    private let fetch: HTTPFetch

    public init(apiKey: String, fetch: @escaping HTTPFetch = OAuthSignIn.urlSession) {
        self.apiKey = apiKey
        self.fetch = fetch
    }

    /// Reads provider-defined options; GPU remains unavailable until Daytona publishes v2 create support.
    public func catalog() async throws -> DaytonaCatalog {
        let cpu: DaytonaCPUCatalog = try await request(path: "/cpu-catalog", at: Self.linuxBaseURL)
        do {
            // Daytona publishes region-specific API hosts. Discover the Mac host instead of
            // assuming a DNS name, which may not be provisioned for every account or region.
            let regions: DaytonaRegionList = try await request(path: "/regions", at: Self.linuxBaseURL)
            guard let host = regions.regions.first(where: { $0.id == Self.macOSRegion })?.apiBaseUrl,
                  let endpoint = Self.validDaytonaEndpoint(host) else {
                throw DaytonaError.macEndpointUnavailable
            }
            let mac: DaytonaMacCatalog = try await request(path: "/mac-catalog", at: endpoint)
            return DaytonaCatalog(cpu: cpu, mac: mac, macAPIBaseURL: endpoint, macAvailabilityMessage: nil)
        } catch {
            // Linux catalog access is useful on its own, but never hide why the Mac API failed.
            return DaytonaCatalog(cpu: cpu, mac: nil, macAPIBaseURL: nil, macAvailabilityMessage: error.localizedDescription)
        }
    }

    /// Only send the project key to HTTPS endpoints Daytona advertises under its own domain.
    private static func validDaytonaEndpoint(_ value: String) -> URL? {
        guard let components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(),
              host == "daytona.com" || host.hasSuffix(".daytona.com") else { return nil }
        return components.url
    }

    public func createLinux(
        name: String, cores: Double, memoryMiB: Int, diskMiB: Int, timeoutSeconds: Int
    ) async throws -> DaytonaCreateResult {
        struct Lifecycle: Encodable {
            let timeoutSeconds: Int
            let onTimeout: String
            let idleExpirySeconds: Int
            let onIdleTimeout: String
        }
        struct Body: Encodable {
            let name: String
            let cpu: Double
            let coresMax: Double
            let memoryMib: Int
            let memoryMaxMib: Int
            let diskMib: Int
            let diskMaxMib: Int
            let regionId: String
            let createTimeoutSeconds: Int
            let lifecyclePolicy: Lifecycle
            let idempotencyKey: String
            let waitSeconds: Int
        }
        return try await send(
            path: "/sandboxes", at: Self.linuxBaseURL, method: "POST",
            body: Body(
                name: name, cpu: cores, coresMax: cores, memoryMib: memoryMiB, memoryMaxMib: memoryMiB,
                diskMib: diskMiB, diskMaxMib: diskMiB, regionId: "earth",
                // This bounds provisioning latency; lifecycle_policy controls billable lifetime.
                createTimeoutSeconds: 600,
                lifecyclePolicy: Lifecycle(timeoutSeconds: timeoutSeconds, onTimeout: "delete", idleExpirySeconds: timeoutSeconds, onIdleTimeout: "delete"),
                idempotencyKey: UUID().uuidString, waitSeconds: 60
            )
        )
    }

    public func createMac(
        name: String, model: DaytonaMacCatalog.ModelOffer, regionID: String, apiBaseURL: URL,
        cores: Int, memoryMiB: Int, diskMiB: Int
    ) async throws -> DaytonaCreateResult {
        struct Lifecycle: Encodable {
            let timeoutSeconds: Int
            let onTimeout: String
        }
        struct Body: Encodable {
            let name: String
            let image: String
            let regionId: String
            let reservation: String
            let autoRenew: Bool
            let persistent: Bool
            let cores: Int
            let memoryMib: Int
            let diskMib: Int
            let lifecyclePolicy: Lifecycle
            let labels: [String: String]
            let createTimeoutSeconds: Int
            let idempotencyKey: String
            let waitSeconds: Int
        }
        return try await send(
            path: "/sandboxes/macos", at: apiBaseURL, method: "POST",
            body: Body(
                // The public create API selects the cheapest reservation that fits these resources.
                // The approval presents the selected catalog model as an upper-bound estimate.
                name: name, image: "base-macos", regionId: regionID, reservation: "new",
                autoRenew: false, persistent: true, cores: cores, memoryMib: memoryMiB, diskMib: diskMiB,
                lifecyclePolicy: Lifecycle(timeoutSeconds: 86_400, onTimeout: "delete"),
                labels: ["muster.target-mac-model": model.model.id],
                createTimeoutSeconds: 3_600, idempotencyKey: UUID().uuidString, waitSeconds: 60
            )
        )
    }

    public func run(_ command: String, in computer: DaytonaComputer, accessToken: String, timeout: Duration) async throws -> DaytonaCommandResult {
        // Daytona's Toolbox API uses camelCase fields (unlike the snake_case control plane)
        // and rejects unknown keys on POST /processes.
        struct Body: Encodable {
            let kind = "exec"
            let shellCommand: String
            let timeoutMs: Int64
        }
        struct Process: Decodable {
            struct Logs: Decodable {
                struct Frame: Decodable {
                    let channel: String
                    let data: String
                }
                let frames: [Frame]
            }
            let id: String
            let state: String
            let exitCode: Int?
            let logs: Logs?
        }
        let endpoint = Self.toolboxEndpoint("processes", for: computer)
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        components?.queryItems = [.init(name: "waitMs", value: "60000"), .init(name: "logs", value: "text")]
        guard let url = components?.url else { throw DaytonaError.invalidURL }
        let encoder = JSONEncoder()
        let process: Process
        do {
            process = try await perform(
                url: url, method: "POST", token: accessToken,
                body: try encoder.encode(Body(shellCommand: command, timeoutMs: Int64(min(timeout.components.seconds, 60) * 1_000))),
                snakeCaseKeys: false
            )
        } catch let DaytonaError.http(401, reason) {
            throw DaytonaError.http(401, "sandbox-toolbox|\(reason)")
        }
        let output = (process.logs?.frames ?? []).map { "[\($0.channel)] \($0.data)" }.joined()
        return DaytonaCommandResult(processID: process.id, output: output, exitCode: process.exitCode, isRunning: process.state != "terminal")
    }

    public func sandboxAccessToken(
        for computer: DaytonaComputer, operations: [String] = ["toolbox:exec"]
    ) async throws -> DaytonaAccessToken {
        struct Body: Encodable { let operations: [String]; let ttlSeconds: Int }
        do {
            return try await send(
                path: "/sandboxes/\(computer.sandboxID)/access-token", at: computer.apiBaseURL, method: "POST",
                body: Body(operations: operations, ttlSeconds: 3_600)
            )
        } catch let DaytonaError.http(401, reason) {
            throw DaytonaError.http(401, "sandbox-access-token|\(reason)")
        }
    }

    /// Reads the provider's current sandbox state instead of relying on its create-time status.
    public func sandbox(id: String, at base: URL) async throws -> DaytonaCreateResult {
        try await request(path: "/sandboxes/\(id)", at: base)
    }

    /// Captures a compressed screen preview for the Computer tab; the short-lived token grants
    /// only the desktop operation and is never written to persistent state.
    public func screenshot(in computer: DaytonaComputer) async throws -> Data {
        let token = try await sandboxAccessToken(for: computer, operations: ["desktop"])
        return try await screenshot(in: computer, accessToken: token.accessToken)
    }

    /// Uses a token already returned at sandbox creation instead of minting another one.
    public func screenshot(in computer: DaytonaComputer, accessToken: String) async throws -> Data {
        let endpoint = Self.toolboxEndpoint("computeruse/screenshot/compressed", for: computer)
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "format", value: "jpeg"),
            URLQueryItem(name: "quality", value: "65"),
            URLQueryItem(name: "scale", value: "0.5"),
        ]
        guard let url = components?.url else { throw DaytonaError.invalidURL }
        let response: DaytonaScreenshot
        do {
            response = try await perform(url: url, method: "GET", token: accessToken, body: nil, snakeCaseKeys: false)
        } catch let DaytonaError.http(401, reason) {
            throw DaytonaError.http(401, "sandbox-toolbox|\(reason)")
        }
        guard let image = Data(base64Encoded: response.screenshot), !image.isEmpty else {
            throw DaytonaError.invalidResponse
        }
        return image
    }

    /// Deletes a sandbox only after Muster has shown and received approval for the action.
    public func delete(_ computer: DaytonaComputer) async throws {
        let url = Self.endpoint("sandboxes/\(computer.sandboxID)", relativeTo: computer.apiBaseURL)
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let (_, response) = try await fetch(request)
        // A 404 means the sandbox already expired or was deleted remotely; let Muster clean up local state.
        guard (200..<300).contains(response.statusCode) || response.statusCode == 204 || response.statusCode == 404 else {
            throw DaytonaError.http(response.statusCode, "Delete request failed.")
        }
    }

    /// Daytona's toolbox proxy routes every sandbox endpoint under `{toolbox_proxy_url}/{sandboxId}/{path}`.
    /// Replaces a `{sandboxId}`/`{sandbox_id}` placeholder (raw or percent-encoded) when present,
    /// or appends `sandboxID` once.
    public static func toolboxEndpoint(_ path: String, for computer: DaytonaComputer) -> URL {
        let baseString = computer.toolboxURL.absoluteString
        let placeholders = ["{sandboxId}", "{sandbox_id}", "%7BsandboxId%7D", "%7Bsandbox_id%7D", "%7bsandboxId%7d", "%7bsandbox_id%7d"]
        let scopedBase: URL
        if placeholders.contains(where: baseString.contains) {
            let replaced = placeholders.reduce(baseString) { current, token in
                current.replacingOccurrences(of: token, with: computer.sandboxID)
            }
            scopedBase = URL(string: replaced) ?? computer.toolboxURL
        } else if computer.toolboxURL.pathComponents.last == computer.sandboxID {
            scopedBase = computer.toolboxURL
        } else {
            scopedBase = computer.toolboxURL.appending(path: computer.sandboxID)
        }
        return endpoint(path, relativeTo: scopedBase)
    }

    /// Appends a relative path while preserving any path prefix on `base` (such as `/v2`).
    private static func endpoint(_ path: String, relativeTo base: URL) -> URL {
        let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
        return base.appending(path: trimmed)
    }

    private func request<T: Decodable>(path: String, at base: URL) async throws -> T {
        let url = Self.endpoint(path, relativeTo: base)
        return try await perform(url: url, method: "GET", token: apiKey, body: nil)
    }

    private func send<T: Decodable, Body: Encodable>(path: String, at base: URL, method: String, body: Body) async throws -> T {
        let url = Self.endpoint(path, relativeTo: base)
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return try await perform(url: url, method: method, token: apiKey, body: try encoder.encode(body))
    }

    private func perform<T: Decodable>(
        url: URL, method: String, token: String, body: Data?, snakeCaseKeys: Bool = true
    ) async throws -> T {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (data, response) = try await fetch(request)
        guard (200..<300).contains(response.statusCode) else {
            let message = (try? JSONDecoder().decode(DaytonaAPIErrorBody.self, from: data).message) ?? "Request failed."
            throw DaytonaError.http(response.statusCode, message)
        }
        let decoder = JSONDecoder()
        if snakeCaseKeys {
            decoder.keyDecodingStrategy = .convertFromSnakeCase
        }
        // Daytona emits RFC 3339 dates with and without fractional seconds across endpoints.
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            for options: ISO8601DateFormatter.Options in [[.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime]] {
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = options
                if let date = formatter.date(from: value) { return date }
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid Daytona date.")
        }
        return try decoder.decode(T.self, from: data)
    }
}

private struct DaytonaAPIErrorBody: Decodable { let message: String }
