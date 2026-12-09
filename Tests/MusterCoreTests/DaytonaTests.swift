import Foundation
import MusterCore
import Testing

/// A strict provider double catches wire-format mistakes without needing a Daytona account.
private final class DaytonaServer: @unchecked Sendable {
    private let lock = NSLock()
    private var storedRequests: [URLRequest] = []
    var requests: [URLRequest] { lock.withLock { storedRequests } }

    func fetch(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { storedRequests.append(request) }
        let response: String
        let status: Int
        switch (request.httpMethod ?? "GET", request.url?.path ?? "") {
        case ("GET", "/cpu-catalog"):
            status = 200
            response = #"{"regions":[{"id":"earth","default_arch":"x86_64","default_type":null}],"cpu_types":[{"id":"zen3","name":"AMD Zen 3","cpu_arch":"x86_64","tier":1,"available":true,"exact_region_ids":["earth"],"fallback_region_ids":[]}],"arches":[{"id":"x86_64","available":true,"region_ids":["earth"]}]}"#
        case ("GET", "/mac-catalog"):
            status = 200
            response = #"{"regions":[{"id":"macos-1","default_model":"m4-10c-16g","models":[{"available":2,"model":{"id":"m4-10c-16g","name":"M4","cores":10,"memory_mib":16384,"disk_mib":131072,"sandbox_disk_mib":65536,"max_sandboxes":4,"default_size":{"cpu":4,"memory":8192,"disk":81920}},"price":{"cents_per_hour":57.4,"period_cents":13780,"currency":"USD","period_seconds":86400}}]}]}"#
        case ("GET", "/regions"):
            status = 200
            response = #"{"default_region_id":"earth","regions":[{"id":"earth","name":"Earth","available":true,"parent_region_ids":[]},{"id":"macos-1","name":"US Macs","available":true,"parent_region_ids":["earth"],"api_base_url":"https://api.macos.daytona.com"}]}"#
        case ("POST", "/sandboxes"):
            status = 202
            response = #"{"id":"sbx-linux","name":"worker","status":"running","toolbox_proxy_url":"https://toolbox.example/api","access_token":"sandbox-token","access_token_expires_at":"2026-11-19T03:00:00Z"}"#
        case ("POST", "/sandboxes/macos"):
            status = 202
            response = #"{"id":"sbx-mac","name":"mac-worker","status":"running","toolbox_proxy_url":"https://toolbox.example/mac","access_token":"mac-sandbox-token","access_token_expires_at":"2026-11-19T03:00:00Z","reservation_id":"rsv-1"}"#
        case ("GET", "/sandboxes/sbx-linux"):
            status = 200
            response = #"{"id":"sbx-linux","name":"worker","status":"running","toolbox_proxy_url":"https://toolbox.example/api"}"#
        case ("POST", "/sandboxes/sbx-linux/access-token"):
            status = 200
            response = #"{"access_token":"short-lived","expires_at":"2026-11-18T03:00:00.123Z","operations":["toolbox:exec"]}"#
        case ("POST", "/api/sbx-linux/processes"), ("POST", "/sbx-linux/processes"):
            status = 201
            response = #"{"id":"proc-1","state":"terminal","exitCode":0,"logs":{"frames":[{"channel":"stdout","data":"daytona\n"}]}}"#
        case ("GET", "/sbx-linux/computeruse/screenshot/compressed"), ("GET", "/api/sbx-linux/computeruse/screenshot/compressed"):
            status = 200
            response = #"{"screenshot":"aGVsbG8=","sizeBytes":5}"#
        default:
            status = 404
            response = #"{"message":"not found"}"#
        }
        let url = request.url!
        return (Data(response.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@MainActor
@Suite("Daytona")
struct DaytonaTests {
    @Test func chatOnlyTeammateRoutesAnExplicitDaytonaSetupWithoutCallingItsBrain() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StateStore(fileURL: directory.appendingPathComponent("state.json"))
        var state = AppState.initial(localBrains: [.openCode])
        state.agents[0].daytonaEnabled = true
        try store.save(state)

        let model = AppModel.offline(store: store, secrets: MemorySecrets())
        let agentID = try #require(model.agents.first?.id)
        model.send(
            "Set up a dedicated Linux cloud computer for me. Show the estimate and wait for approval.",
            to: agentID
        )
        await model.waitForReply(agentID)

        #expect(model.messages(for: agentID).last?.content.contains("Connect your Daytona project") == true)
        #expect(model.messages(for: agentID).contains(where: { $0.activity?.kind == .cloudComputer }) == false)
    }

    @Test func chatOnlyTeammateResumesAnUnresolvedDaytonaRequestWithoutCallingItsBrain() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StateStore(fileURL: directory.appendingPathComponent("state.json"))
        var state = AppState.initial(localBrains: [.openCode])
        state.agents[0].daytonaEnabled = true
        let agentID = try #require(state.agents.first?.id)
        state.conversations = [Conversation(agentID: agentID, messages: [
            ChatMessage(role: .user, content: "Set up a dedicated Linux cloud computer for me."),
            ChatMessage(role: .assistant, content: "Sigo sin herramientas en este chat; no puedo abrir el catálogo de Daytona."),
        ])]
        try store.save(state)

        let model = AppModel.offline(store: store, secrets: MemorySecrets())
        model.send("Por lo de Daytona, prueba ahora.", to: agentID)
        await model.waitForReply(agentID)

        #expect(model.messages(for: agentID).last?.content.contains("Connect your Daytona project") == true)
        #expect(model.messages(for: agentID).contains(where: { $0.activity?.kind == .cloudComputer }) == false)
    }

    @Test func authenticationAndPermissionErrorsGiveDifferentRecoverySteps() {
        #expect(DaytonaError.http(401, "unauthorized").localizedDescription.contains("project API key"))
        #expect(DaytonaError.http(401, "unauthorized").localizedDescription.contains("Project API keys"))
        #expect(DaytonaError.http(401, "sandbox-access-token|missing scope").localizedDescription.contains("missing scope"))
        #expect(DaytonaError.http(401, "sandbox-toolbox|unauthorized").localizedDescription.contains("sandbox toolbox"))
        #expect(DaytonaError.http(403, "forbidden").localizedDescription.contains("sandbox permissions"))
    }

    @Test func sandboxNamesAreValidProviderSlugs() {
        #expect(DaytonaClient.sandboxName(from: "VP of Growth computer") == "muster-vp-of-growth-computer")
        #expect(DaytonaClient.sandboxName(from: "../sbx_bad prefix") == "muster-sbx_bad-prefix")
        #expect(DaytonaClient.sandboxName(from: "á" + String(repeating: "Very Long Name ", count: 20)).count <= 128)
        #expect(DaytonaClient.sandboxName(from: "" ) == "muster-teammate-computer")
    }

    @Test func catalogDecodesProviderSnakeCaseFieldsAndFractionalPrices() async throws {
        let server = DaytonaServer()
        let catalog = try await DaytonaClient(apiKey: "test", fetch: server.fetch).catalog()

        #expect(catalog.cpu.cpuTypes.first?.exactRegionIds == ["earth"])
        #expect(catalog.cpu.arches.first?.regionIds == ["earth"])
        let periodDigits = catalog.mac?.regions.first?.models.first?.price?.periodPrice.filter(\.isNumber)
        let hourlyDigits = catalog.mac?.regions.first?.models.first?.price?.hourlyPrice.filter(\.isNumber)
        #expect(periodDigits == "13780")
        #expect(hourlyDigits == "057")
        #expect(catalog.macAPIBaseURL?.host == "api.macos.daytona.com")
        #expect(server.requests.first(where: { $0.url?.path == "/mac-catalog" })?.url?.host == "api.macos.daytona.com")
    }

    @Test func linuxCreateUsesValidMibKeysAndDeletesAtItsRuntimeLimit() async throws {
        let server = DaytonaServer()
        let result = try await DaytonaClient(apiKey: "test", fetch: server.fetch).createLinux(
            name: "worker", cores: 1, memoryMiB: 4_096, diskMiB: 10_240, timeoutSeconds: 7_200
        )
        let body = try #require(server.requests.last?.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let lifecycle = try #require(json["lifecycle_policy"] as? [String: Any])

        #expect(result.toolboxProxyUrl.host == "toolbox.example")
        #expect(result.accessToken == "sandbox-token")
        #expect(result.accessTokenExpiresAt != nil)
        #expect(json["memory_mib"] as? Int == 4_096)
        #expect(json["disk_mib"] as? Int == 10_240)
        #expect(json["cpu"] as? Double == 1)
        #expect(json["cores_max"] as? Double == 1)
        #expect(json["memory_mi_b"] == nil)
        #expect(lifecycle["timeout_seconds"] as? Int == 7_200)
        #expect(lifecycle["on_timeout"] as? String == "delete")
    }

    @Test func sandboxReadRefreshesItsCurrentProviderStatus() async throws {
        let server = DaytonaServer()
        let sandbox = try await DaytonaClient(apiKey: "test", fetch: server.fetch)
            .sandbox(id: "sbx-linux", at: DaytonaClient.linuxBaseURL)

        #expect(sandbox.status == "running")
        #expect(sandbox.toolboxProxyUrl.host == "toolbox.example")
    }

    @Test func macCreateDisablesRenewalAndSetsIts24HourCleanup() async throws {
        let server = DaytonaServer()
        let offer = try #require(try await DaytonaClient(apiKey: "test", fetch: server.fetch).catalog().mac?.regions.first?.models.first)
        let result = try await DaytonaClient(apiKey: "test", fetch: server.fetch).createMac(
            name: "mac-worker", model: offer, regionID: "macos-1", apiBaseURL: URL(string: "https://api.macos.daytona.com")!,
            cores: 4, memoryMiB: 8_192, diskMiB: 81_920
        )
        let body = try #require(server.requests.last?.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let lifecycle = try #require(json["lifecycle_policy"] as? [String: Any])

        #expect(result.reservationId == "rsv-1")
        #expect(json["auto_renew"] as? Bool == false)
        #expect(json["image"] as? String == "base-macos")
        #expect(json["reservation"] as? String == "new")
        #expect(lifecycle["timeout_seconds"] as? Int == 86_400)
        #expect(lifecycle["on_timeout"] as? String == "delete")
    }

    @Test func computerScreenUsesANarrowDesktopTokenAndDecodesTheImage() async throws {
        let server = DaytonaServer()
        let computer = DaytonaComputer(
            sandboxID: "sbx-linux", agentID: UUID(), name: "worker", platform: .linux,
            regionID: "earth", apiBaseURL: DaytonaClient.linuxBaseURL,
            toolboxURL: URL(string: "https://toolbox.example/api")!, createdAt: .now
        )
        let image = try await DaytonaClient(apiKey: "test", fetch: server.fetch).screenshot(in: computer)
        let tokenRequest = try #require(server.requests.first(where: { $0.url?.path == "/sandboxes/sbx-linux/access-token" }))
        let body = try #require(tokenRequest.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])

        #expect(image == Data("hello".utf8))
        #expect(json["operations"] as? [String] == ["desktop"])
        #expect(server.requests.last?.url?.path == "/api/sbx-linux/computeruse/screenshot/compressed")
    }

    @Test func remoteRunScopesToolboxURLBySandboxIDAndUsesCamelCaseProcessSchema() async throws {
        let server = DaytonaServer()
        let computer = DaytonaComputer(
            sandboxID: "sbx-linux", agentID: UUID(), name: "worker", platform: .linux,
            regionID: "earth", apiBaseURL: DaytonaClient.linuxBaseURL,
            toolboxURL: URL(string: "https://toolbox.example/api")!, createdAt: .now
        )
        let result = try await DaytonaClient(apiKey: "test", fetch: server.fetch)
            .run("whoami", in: computer, accessToken: "sandbox-token", timeout: .seconds(30))
        let request = try #require(server.requests.last)
        let body = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])

        #expect(request.url?.path == "/api/sbx-linux/processes")
        #expect(json["shellCommand"] as? String == "whoami")
        #expect(json["timeoutMs"] as? Int == 30_000)
        #expect(json["shell_command"] == nil)
        #expect(result.exitCode == 0)
        #expect(result.isRunning == false)
        #expect(result.output == "[stdout] daytona\n")
    }

    @Test func toolboxEndpointHandlesPlaceholdersAndAvoidsDoubleAppendingSandboxID() {
        let base = DaytonaComputer(
            sandboxID: "sbx-123", agentID: UUID(), name: "worker", platform: .linux,
            regionID: "earth", apiBaseURL: DaytonaClient.linuxBaseURL,
            toolboxURL: URL(string: "https://proxy.daytona.com/toolbox")!, createdAt: .now
        )
        #expect(DaytonaClient.toolboxEndpoint("processes", for: base).absoluteString == "https://proxy.daytona.com/toolbox/sbx-123/processes")

        var alreadyScoped = base
        alreadyScoped.toolboxURL = URL(string: "https://proxy.daytona.com/toolbox/sbx-123")!
        #expect(DaytonaClient.toolboxEndpoint("processes", for: alreadyScoped).absoluteString == "https://proxy.daytona.com/toolbox/sbx-123/processes")

        var templated = base
        templated.toolboxURL = URL(string: "https://proxy.daytona.com/toolbox/{sandboxId}")!
        #expect(DaytonaClient.toolboxEndpoint("processes", for: templated).absoluteString == "https://proxy.daytona.com/toolbox/sbx-123/processes")
    }

    @Test func screenshotCanUseTheTokenReturnedAtSandboxCreation() async throws {
        let server = DaytonaServer()
        let computer = DaytonaComputer(
            sandboxID: "sbx-linux", agentID: UUID(), name: "worker", platform: .linux,
            regionID: "earth", apiBaseURL: DaytonaClient.linuxBaseURL,
            toolboxURL: URL(string: "https://toolbox.example/api")!, createdAt: .now
        )
        let image = try await DaytonaClient(apiKey: "test", fetch: server.fetch)
            .screenshot(in: computer, accessToken: "sandbox-token")

        #expect(image == Data("hello".utf8))
        #expect(server.requests.contains(where: { $0.url?.path.hasSuffix("/access-token") == true }) == false)
        #expect(server.requests.first(where: { $0.url?.path.contains("screenshot") == true })?
            .value(forHTTPHeaderField: "Authorization") == "Bearer sandbox-token")
    }

    @Test func sandboxTokensDecodeFractionalRFC3339Expiry() async throws {
        let server = DaytonaServer()
        let computer = DaytonaComputer(
            sandboxID: "sbx-linux", agentID: UUID(), name: "worker", platform: .linux,
            regionID: "earth", apiBaseURL: DaytonaClient.linuxBaseURL,
            toolboxURL: URL(string: "https://toolbox.example")!, createdAt: .now
        )
        let token = try await DaytonaClient(apiKey: "test", fetch: server.fetch).sandboxAccessToken(for: computer)

        #expect(token.accessToken == "short-lived")
        #expect(token.operations == ["toolbox:exec"])
        #expect(token.expiresAt > .distantPast)
    }

    @Test func screenshotUsesADesktopOnlyToken() async throws {
        let server = DaytonaServer()
        let computer = DaytonaComputer(
            sandboxID: "sbx-linux", agentID: UUID(), name: "worker", platform: .linux,
            regionID: "earth", apiBaseURL: DaytonaClient.linuxBaseURL,
            toolboxURL: URL(string: "https://toolbox.example")!, createdAt: .now
        )
        let image = try await DaytonaClient(apiKey: "test", fetch: server.fetch).screenshot(in: computer)
        let tokenRequest = try #require(server.requests.first(where: { $0.url?.path == "/sandboxes/sbx-linux/access-token" }))
        let body = try #require(tokenRequest.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let operations = try #require(json["operations"] as? [String])

        #expect(image == Data("hello".utf8))
        #expect(operations == ["desktop"])
    }
}
