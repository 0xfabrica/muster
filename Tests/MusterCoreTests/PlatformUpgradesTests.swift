import Foundation
@testable import MusterCore
import Testing

@Suite("Platform & UX Upgrades", .serialized)
struct PlatformUpgradesTests {
    // MARK: - Native Anthropic Provider with Prompt Caching

    @Test func anthropicRequestAddsPromptCachingBreakpointsAndNativeThinking() throws {
        let tool = ToolSpec(
            name: "read_file",
            description: "Read file",
            parameters: .object(["type": .string("object"), "properties": .object(["path": .object(["type": .string("string")])])])
        )
        let call1 = ToolCall(id: "toolu_1", name: "read_file", arguments: #"{"path":"a.swift"}"#)
        let call2 = ToolCall(id: "toolu_2", name: "read_file", arguments: #"{"path":"b.swift"}"#)
        let data = try AnthropicProvider.requestBody(
            model: "claude-sonnet-5-5",
            turns: [
                ChatTurn(role: .system, content: "You are Lead."),
                ChatTurn(role: .user, content: "Compare a and b."),
                ChatTurn(role: .assistant, content: "Reading.", toolCalls: [call1, call2]),
                .toolResult(for: call1, "content A"),
                .toolResult(for: call2, "content B"),
                ChatTurn(role: .assistant, content: "Done."),
                ChatTurn(role: .user, content: "Summarize."),
            ],
            tools: [tool],
            effort: .high
        )
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["model"] as? String == "claude-sonnet-5-5")
        #expect(json["stream"] as? Bool == true)
        #expect((json["thinking"] as? [String: Any])?["type"] as? String == "enabled")
        #expect((json["max_tokens"] as? Int ?? 0) > ((json["thinking"] as? [String: Any])?["budget_tokens"] as? Int ?? 0))

        // System block carries ephemeral cache_control.
        let system = try #require(json["system"] as? [[String: Any]])
        #expect((system.first?["cache_control"] as? [String: String])?["type"] == "ephemeral")

        // Final tool carries ephemeral cache_control.
        let tools = try #require(json["tools"] as? [[String: Any]])
        #expect((tools.last?["cache_control"] as? [String: String])?["type"] == "ephemeral")

        // Consecutive tool results merge into a single user message, and the penultimate user turn is cached.
        let messages = try #require(json["messages"] as? [[String: Any]])
        #expect(messages.map { $0["role"] as? String } == ["user", "assistant", "user", "assistant", "user"])
        let mergedToolBlocks = try #require(messages[2]["content"] as? [[String: Any]])
        #expect(mergedToolBlocks.count == 2)
        #expect((mergedToolBlocks.last?["cache_control"] as? [String: String])?["type"] == "ephemeral")
    }

    @Test func anthropicSSEParserHandlesThinkingTextToolCallsAndCacheUsage() throws {
        var parser = AnthropicSSEParser()
        var events: [StreamEvent] = []
        let lines = [
            #"data: {"type":"message_start","message":{"usage":{"input_tokens":200,"cache_read_input_tokens":1800,"cache_creation_input_tokens":100,"output_tokens":0}}}"#,
            #"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Checking diff."}}"#,
            #"data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Looking at it."}}"#,
            #"data: {"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"toolu_9","name":"read_file","input":{}}}"#,
            #"data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"path\":"}}"#,
            #"data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"\"App.swift\"}"}}"#,
            #"data: {"type":"content_block_stop","index":2}"#,
            #"data: {"type":"message_delta","usage":{"output_tokens":85}}"#,
            #"data: {"type":"message_stop"}"#,
        ]
        for line in lines {
            events += try parser.parse(line)
        }
        events += parser.finish()

        #expect(events.contains(.thinking("Checking diff.")))
        #expect(events.contains(.text("Looking at it.")))
        #expect(events.contains(.toolCall(ToolCall(id: "toolu_9", name: "read_file", arguments: #"{"path":"App.swift"}"#))))
        #expect(events.contains(.usage(TokenUsage(input: 2100, output: 85, cached: 1800, reasoning: 0))))
    }

    @Test func anthropicProviderStreamsAndRetriesWithoutThinkingOn400() async throws {
        AnthropicStubProtocol.respond([
            (400, #"{"error":{"type":"invalid_request_error","message":"thinking budget_tokens not supported"}}"#),
            (200, """
            data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Ready."}}

            data: {"type":"message_delta","usage":{"output_tokens":4}}

            data: {"type":"message_stop"}

            """),
        ])
        let provider = AnthropicProvider(
            baseURL: URL(string: "https://api.anthropic.com/v1")!,
            apiKey: "sk-ant-test",
            session: AnthropicStubProtocol.session()
        )
        var events: [StreamEvent] = []
        for try await event in provider.stream(model: "claude-sonnet-5-5", turns: [ChatTurn(role: .user, content: "hi")], tools: [], effort: .high) {
            events.append(event)
        }
        #expect(events.contains(.text("Ready.")))
    }

    // MARK: - Local Brains live tool streaming & Codex/OpenCode project mode

    @Test func localBrainsParseLiveToolActivityEvents() {
        let claudeLine = #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read","input":{"file_path":"Sources/AppModel.swift"}}]}}"#
        #expect(LocalBrain.claudeCode.parse(claudeLine) == .tool(name: "Read", detail: "Sources/AppModel.swift"))

        let codexCmd = #"{"type":"item.started","item":{"type":"command_execution","command":"swift test"}}"#
        #expect(LocalBrain.codex.parse(codexCmd) == .tool(name: "Bash", detail: "swift test"))

        let codexEdit = #"{"type":"item.completed","item":{"type":"file_change","changes":[{"path":"Sources/Tools.swift"}]}}"#
        #expect(LocalBrain.codex.parse(codexEdit) == .tool(name: "Edit", detail: "Sources/Tools.swift"))

        let openCodeTool = #"{"type":"tool_use","part":{"tool":"grep","state":{"input":{"pattern":"Retry"}}}}"#
        #expect(LocalBrain.openCode.parse(openCodeTool) == .tool(name: "grep", detail: "Retry"))
    }

    @Test func codexAndOpenCodeSupportOwnToolsModeInProjects() {
        let codexOwn = LocalBrain.codex.arguments(model: "", system: "Be concise.", prompt: "fix bug", access: .ownTools)
        #expect(codexOwn.contains("--full-auto"))
        #expect(!codexOwn.contains("shell_tool"))

        let codexChat = LocalBrain.codex.arguments(model: "", system: "Be concise.", prompt: "hi", access: .chat)
        #expect(codexChat.contains("shell_tool"))
        #expect(codexChat.contains("read-only"))

        let openCodeOwn = LocalBrain.openCode.arguments(model: "opencode/test-free", system: nil, prompt: "edit", access: .ownTools)
        #expect(!openCodeOwn.contains("--pure"))
        #expect(LocalBrain.openCode.environment(for: .ownTools).isEmpty)
        #expect(LocalBrain.openCode.environment(for: .chat)["OPENCODE_CONFIG_CONTENT"] != nil)
    }

    @MainActor
    @Test func localToolEventsAppearAsLiveActivityStepsBeforeTheReply() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = StateStore(fileURL: dir.appendingPathComponent("state.json"))
        let provider = ScriptedProvider([
            [.localTool(name: "Read", detail: "Sources/Main.swift"), .localTool(name: "Bash", detail: "swift build"), .text("Fixed it.")],
        ])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in provider }
        let agent = try #require(model.agents.first)

        model.send("fix build", to: agent.id)
        await model.waitForReply(agent.id)

        let messages = model.messages(for: agent.id)
        #expect(messages.contains { $0.activity?.kind == .read && $0.activity?.subject == "Sources/Main.swift" })
        #expect(messages.contains { $0.activity?.kind == .command && $0.activity?.subject == "swift build" })
        #expect(messages.last?.content == "Fixed it.")
    }

    // MARK: - Parallel first-round Code Rooms & Code Review Crew

    @MainActor
    @Test func everyoneMessageRunsFirstRoundInParallelOnTheSameSnapshot() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = StateStore(fileURL: dir.appendingPathComponent("state.json"))
        try store.save(AppState.demo())

        let lead = ScriptedProvider(text: "Lead independent critique.")
        let rentals = ScriptedProvider(text: "Rentals independent critique.")
        let fleet = ScriptedProvider(text: "Fleet independent critique.")
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { config, _ in
            switch config.name {
            case "Anthropic": lead
            case "xAI": rentals
            case "OpenAI": fleet
            default: ScriptedProvider(text: "ok")
            }
        }
        let ids = Dictionary(uniqueKeysWithValues: model.agents.map { ($0.name, $0.id) })
        let room = model.addRoom(name: "PR Review", memberIDs: [ids["Lead"]!, ids["Rentals"]!, ids["Fleet"]!])

        model.post("Everyone review this design", to: room.id)
        await model.waitForRoom(room.id)

        let messages = try #require(model.room(room.id)?.messages)
        #expect(messages.count == 4)
        #expect(messages[1].content == "Lead independent critique.")
        #expect(messages[2].content == "Rentals independent critique.")
        #expect(messages[3].content == "Fleet independent critique.")
        // Because the first round ran on the same pre-round snapshot, Fleet never saw Lead's answer.
        let fleetPrompt = fleet.received.first?.turns.compactMap(\.content).joined(separator: "\n") ?? ""
        #expect(!fleetPrompt.contains("Lead independent critique"))
    }

    @MainActor
    @Test func createCodeReviewCrewCreatesThreeTeammatesAndSharedRoom() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let repo = dir.appendingPathComponent("my-repo")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

        let store = StateStore(fileURL: dir.appendingPathComponent("state.json"))
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        let room = model.createCodeReviewCrew(project: repo)

        #expect(room.name == "my-repo Review")
        #expect(room.memberIDs.count == 3)
        #expect(room.projectURL?.lastPathComponent == "my-repo")
        #expect(model.selectedRoomID == room.id)
        let names = room.memberIDs.compactMap { model.agent($0)?.name }
        #expect(names == ["Architect", "Reviewer", "Security"])
    }

    // MARK: - Onboarding state & backward compatibility

    @MainActor
    @Test func onboardingShowsOnFreshInstallAndStaysOffForExistingState() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = StateStore(fileURL: dir.appendingPathComponent("state.json"))

        // Fresh launch needs onboarding until completed.
        let fresh = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        #expect(fresh.needsOnboarding)
        fresh.completeOnboarding()
        #expect(!fresh.needsOnboarding)
        fresh.flushSave()

        // Existing saved JSON from older releases (missing `onboardingCompleted`) decodes as completed.
        var raw = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: store.fileURL)) as? [String: Any])
        raw.removeValue(forKey: "onboardingCompleted")
        let legacyData = try JSONSerialization.data(withJSONObject: raw)
        let decoded = try JSONDecoder().decode(AppState.self, from: legacyData)
        #expect(decoded.onboardingCompleted)
    }
}

private final class AnthropicStubProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var queue: [(Int, String)] = []

    static func respond(_ items: [(Int, String)]) {
        lock.withLock { queue = items }
    }

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Self.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let next = Self.lock.withLock { () -> (Int, String) in
            guard !Self.queue.isEmpty else { return (500, "unexpected request") }
            return Self.queue.removeFirst()
        }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: next.0, httpVersion: nil,
            headerFields: ["Content-Type": "text/event-stream"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(next.1.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
