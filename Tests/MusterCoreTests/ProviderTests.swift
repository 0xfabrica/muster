import Foundation
@testable import MusterCore
import Testing

@Suite("Server-sent events")
struct ServerSentEventsTests {
    @Test func textDelta() {
        let line = #"data: {"choices":[{"delta":{"content":"Hola"}}]}"#
        #expect(ServerSentEvents.parse(line) == [.delta("Hola")])
    }

    @Test func doneMarker() {
        #expect(ServerSentEvents.parse("data: [DONE]") == [.done])
    }

    @Test func roleOnlyDeltaAndKeepAlivesAreIgnored() {
        #expect(ServerSentEvents.parse(#"data: {"choices":[{"delta":{"role":"assistant"}}]}"#).isEmpty)
        #expect(ServerSentEvents.parse(": keep-alive").isEmpty)
        #expect(ServerSentEvents.parse("").isEmpty)
        #expect(ServerSentEvents.parse("event: ping").isEmpty)
    }

    @Test func errorInsideTheStream() {
        let line = #"data: {"error":{"message":"rate limited"}}"#
        #expect(ServerSentEvents.parse(line) == [.error("rate limited")])
    }

    @Test func toolCallFragmentsAndFinish() {
        let first = #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"ask_teammate","arguments":""}}]}}]}"#
        let last = #"data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}"#
        #expect(ServerSentEvents.parse(first) == [
            .toolCallFragment(.init(index: 0, id: "call_1", name: "ask_teammate", arguments: "")),
        ])
        #expect(ServerSentEvents.parse(last) == [.finished])
    }

    @Test func assemblerJoinsArgumentsInOrder() {
        var assembler = ToolCallAssembler()
        assembler.add(.init(index: 1, id: "b", name: "ask_teammate", arguments: #"{"teammate":"#))
        assembler.add(.init(index: 0, id: "a", name: "ask_teammate", arguments: #"{"teammate":"Fleet","#))
        assembler.add(.init(index: 0, id: nil, name: nil, arguments: #""message":"hi"}"#))
        assembler.add(.init(index: 1, id: nil, name: nil, arguments: #""Inbox","message":"yo"}"#))
        #expect(assembler.drain() == [
            ToolCall(id: "a", name: "ask_teammate", arguments: #"{"teammate":"Fleet","message":"hi"}"#),
            ToolCall(id: "b", name: "ask_teammate", arguments: #"{"teammate":"Inbox","message":"yo"}"#),
        ])
        #expect(assembler.drain().isEmpty)
    }
}

@Suite("OpenAI-compatible provider", .serialized)
struct OpenAICompatibleProviderTests {
    let baseURL = URL(string: "https://example.test/v1")!

    func json(_ request: URLRequest) throws -> [String: Any] {
        let body = try #require(request.httpBody)
        return try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    @Test func requestShape() throws {
        let provider = OpenAICompatibleProvider(baseURL: baseURL, apiKey: "sk-test")
        let request = try provider.makeRequest(model: "grok-4", turns: [ChatTurn(role: .user, content: "hi")])

        #expect(request.url?.absoluteString == "https://example.test/v1/chat/completions")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")

        let body = try json(request)
        #expect(body["model"] as? String == "grok-4")
        #expect(body["stream"] as? Bool == true)
        #expect(body["tools"] == nil)
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.count == 1)
        #expect(messages[0]["role"] as? String == "user")
        #expect(messages[0]["content"] as? String == "hi")
    }

    @Test func noKeyNoAuthorizationHeader() throws {
        let provider = OpenAICompatibleProvider(baseURL: baseURL, apiKey: nil)
        let request = try provider.makeRequest(model: "m", turns: [])
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func toolsAndToolTurnsOnTheWire() throws {
        let call = ToolCall(id: "call_1", name: "ask_teammate", arguments: #"{"teammate":"Fleet","message":"hi"}"#)
        let tool = ToolSpec(name: "ask_teammate", description: "Ask", parameters: .object(["type": .string("object")]))
        let request = try OpenAICompatibleProvider(baseURL: baseURL, apiKey: nil).makeRequest(
            model: "m",
            turns: [ChatTurn(role: .assistant, content: nil, toolCalls: [call]), .toolResult(for: call, "2 invoices")],
            tools: [tool]
        )
        let body = try json(request)
        let tools = try #require(body["tools"] as? [[String: Any]])
        #expect(tools.first?["type"] as? String == "function")
        #expect((tools.first?["function"] as? [String: Any])?["name"] as? String == "ask_teammate")

        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages[0]["content"] is NSNull)
        let wireCall = try #require((messages[0]["tool_calls"] as? [[String: Any]])?.first)
        #expect(wireCall["id"] as? String == "call_1")
        #expect((wireCall["function"] as? [String: Any])?["arguments"] as? String == call.arguments)
        #expect(messages[1]["role"] as? String == "tool")
        #expect(messages[1]["tool_call_id"] as? String == "call_1")
    }

    @Test func streamsDeltasUntilDone() async throws {
        StubProtocol.respond(status: 200, body: """
        data: {"choices":[{"delta":{"role":"assistant"}}]}

        data: {"choices":[{"delta":{"content":"Hola, "}}]}

        data: {"choices":[{"delta":{"content":"equipo"}}]}

        data: [DONE]

        """)
        let provider = OpenAICompatibleProvider(baseURL: baseURL, apiKey: nil, session: StubProtocol.session())

        var events: [StreamEvent] = []
        for try await event in provider.stream(model: "m", turns: [ChatTurn(role: .user, content: "hi")]) {
            events.append(event)
        }
        #expect(events == [.text("Hola, "), .text("equipo")])
    }

    @Test func streamsAToolCallInPieces() async throws {
        StubProtocol.respond(status: 200, body: """
        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_9","function":{"name":"ask_teammate","arguments":""}}]}}]}

        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\\"teammate\\":\\"Fleet\\","}}]}}]}

        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\\"message\\":\\"hi\\"}"}}]}}]}

        data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

        data: [DONE]

        """)
        let provider = OpenAICompatibleProvider(baseURL: baseURL, apiKey: nil, session: StubProtocol.session())

        var events: [StreamEvent] = []
        for try await event in provider.stream(model: "m", turns: []) { events.append(event) }
        #expect(events == [
            .toolCall(ToolCall(id: "call_9", name: "ask_teammate", arguments: #"{"teammate":"Fleet","message":"hi"}"#)),
        ])
    }

    @Test func aModelThatRefusesEffortBesideToolsIsAskedAgainWithoutIt() async throws {
        StubProtocol.respond([
            (400, #"{"error":{"message":"Function tools with reasoning_effort are not supported for gpt-5.6-luna in /v1/chat/completions. To use function tools, use /v1/responses or set reasoning_effort to 'none'.","type":"invalid_request_error"}}"#),
            (200, """
            data: {"choices":[{"delta":{"content":"Hola"}}]}

            data: [DONE]

            """),
        ])
        let provider = OpenAICompatibleProvider(baseURL: baseURL, apiKey: "sk", session: StubProtocol.session())
        let tool = ToolSpec(name: "read_file", description: "Read", parameters: .object(["type": .string("object")]))
        var events: [StreamEvent] = []
        for try await event in provider.stream(
            model: "gpt-5.6-luna", turns: [ChatTurn(role: .user, content: "hi")], tools: [tool], effort: .medium
        ) {
            events.append(event)
        }
        #expect(events == [.text("Hola")])
        #expect(OpenAICompatibleProvider.refusesEffortWithTools(.http(
            status: 400, body: #"{"error":{"message":"Function tools with reasoning_effort are not supported"}}"#
        )))
        #expect(!OpenAICompatibleProvider.refusesEffortWithTools(.stream("reasoning_effort not supported")))
    }

    @Test func automaticAlsoRetriesWithAnExplicitNone() async throws {
        StubProtocol.respond([
            (400, #"{"error":{"message":"Function tools with reasoning_effort are not supported for gpt-5.6-luna in /v1/chat/completions. To use function tools, use /v1/responses or set reasoning_effort to 'none'."}}"#),
            (200, """
            data: {"choices":[{"delta":{"content":"Hola"}}]}

            data: [DONE]

            """),
        ])
        let provider = OpenAICompatibleProvider(baseURL: baseURL, apiKey: "sk", session: StubProtocol.session())
        let tool = ToolSpec(name: "read_file", description: "Read", parameters: .object(["type": .string("object")]))
        var events: [StreamEvent] = []
        for try await event in provider.stream(
            model: "gpt-5.6-luna", turns: [ChatTurn(role: .user, content: "hi")], tools: [tool], effort: .automatic
        ) {
            events.append(event)
        }
        #expect(events == [.text("Hola")])
    }

    @Test func theRetryNamesNoReasoning() throws {
        let provider = OpenAICompatibleProvider(baseURL: baseURL, apiKey: nil)
        let request = try provider.makeRequest(
            model: "gpt-5.6-luna", turns: [ChatTurn(role: .user, content: "hi")],
            tools: [ToolSpec(name: "read_file", description: "Read", parameters: .object(["type": .string("object")]))],
            effort: .automatic, reasoningNone: true
        )
        let data = try #require(request.httpBody)
        let object = try JSONSerialization.jsonObject(with: data)
        let body = try #require(object as? [String: Any])
        #expect(body["reasoning_effort"] as? String == "none")
    }

    @Test func httpErrorCarriesStatusAndBody() async throws {
        StubProtocol.respond(status: 401, body: #"{"error":"bad key"}"#)
        let provider = OpenAICompatibleProvider(baseURL: baseURL, apiKey: "nope", session: StubProtocol.session())

        await #expect(throws: ProviderError.http(status: 401, body: #"{"error":"bad key"}"#)) {
            for try await _ in provider.stream(model: "m", turns: []) {}
        }
    }
}

/// Answers every request with a canned status and body, or a sequence of them.
final class StubProtocol: URLProtocol {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var body = Data()
    nonisolated(unsafe) static var queued: [(status: Int, body: String)] = []

    static func respond(status: Int, body: String) {
        self.status = status
        self.body = Data(body.utf8)
        queued = []
    }

    /// The next answers, in order; once they run out the canned status and body repeat.
    static func respond(_ answers: [(Int, String)]) {
        queued = answers
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let answer: (status: Int, body: String)
        if Self.queued.isEmpty {
            answer = (Self.status, String(decoding: Self.body, as: UTF8.self))
        } else {
            answer = Self.queued.removeFirst()
        }
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: answer.status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "text/event-stream"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
@Suite("Thinking")
struct ThinkingTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    @Test func reasoningIsReadFromTheStream() {
        let line = #"data: {"choices":[{"delta":{"reasoning_content":"Let me see"}}]}"#
        #expect(ServerSentEvents.parse(line) == [.reasoning("Let me see")])
        let both = #"data: {"choices":[{"delta":{"reasoning":"hm","content":"Hi"}}]}"#
        #expect(ServerSentEvents.parse(both) == [.reasoning("hm"), .delta("Hi")])
    }

    @Test func aReplyShowsThinkingUntilItsFirstWord() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StateStore(fileURL: directory.appendingPathComponent("state.json"))
        let gate = AsyncStream<Void>.makeStream()
        let provider = ThinkingFirstProvider(gate: gate.stream)
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider })
        let agent = try #require(model.agents.first)

        model.send("think first", to: agent.id)
        await eventually { !model.thinking.isEmpty }
        #expect(model.thinking.count == 1)
        gate.continuation.yield()
        await model.waitForReply(agent.id)
        #expect(model.thinking.isEmpty)
        #expect(model.messages(for: agent.id).last?.content == "Here.")
    }
}

/// Thinks, waits for the test, then answers.
private struct ThinkingFirstProvider: ChatProvider {
    let gate: AsyncStream<Void>

    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            Task {
                continuation.yield(.thinking("weighing it"))
                for await _ in gate { break }
                continuation.yield(.text("Here."))
                continuation.finish()
            }
        }
    }
}

@Suite("Provider marks")
struct ProviderBrandTests {
    private func brand(_ url: String, name: String = "Custom") -> String? {
        ProviderConfig(name: name, baseURL: URL(string: url)!, defaultModel: "m").brand
    }

    @Test func everyPresetHasItsMark() {
        let marks = ProviderConfig.presets().map { ($0.name, $0.brand) }
        #expect(marks.allSatisfy { $0.1 != nil }, "\(marks)")
        #expect(ProviderConfig.presets().first { $0.name == "Anthropic" }?.brand == "claude")
        #expect(LocalBrain.claudeCode.preset().brand == "claude")
        #expect(LocalBrain.openCode.preset().brand == "opencode")
        #expect(ChatGPTPlan.preset().brand == "openai")
    }

    @Test func customProvidersAreKnownByTheirHost() {
        #expect(brand("https://generativelanguage.googleapis.com/v1beta/openai") == "gemini")
        #expect(brand("https://openrouter.ai/api/v1") == "openrouter")
        #expect(brand("https://api.mistral.ai/v1") == "mistral")
        #expect(brand("https://api.groq.com/openai/v1") == "groq")
        #expect(brand("http://localhost:11434/v1", name: "Ollama") == "ollama")
        #expect(brand("https://api.moonshot.ai/v1") == "kimi")
        #expect(brand("https://dashscope-intl.aliyuncs.com/compatible-mode/v1") == "qwen")
    }

    @Test func anUnknownHostHasNoMark() {
        #expect(brand("http://localhost:1234/v1", name: "LM Studio") == nil)
    }
}

@Suite("Picking a model the provider still offers")
struct ModelChoiceTests {
    @Test func theNewestMatchingChatModelWins() {
        let ids = ["models/gemini-3.6-flash", "models/gemini-3.8-flash", "models/gemini-3.8-flash-tts",
                   "models/text-embedding-004", "models/gemini-3.8-pro"]
        #expect(ModelChoice.pick(from: ids, hint: "flash") == "gemini-3.8-flash")
        #expect(ModelChoice.pick(from: ["kimi-k2.6", "kimi-k3", "moonshot-v1-8k"], hint: "kimi-k") == "kimi-k3")
    }

    @Test func withoutAMatchTheFirstChatModelIsTaken() {
        #expect(ModelChoice.pick(from: ["whisper-1", "llama-3.3-70b"], hint: "nothing") == "llama-3.3-70b")
        #expect(ModelChoice.pick(from: [], hint: "flash") == nil)
    }
}

/// Answers only for models it lists, like a provider that retired its old names.
private struct RotatingProvider: ChatProvider {
    let offered: [String]
    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            if offered.contains(model) {
                continuation.yield(.text("OK"))
                continuation.finish()
            } else {
                continuation.finish(throwing: ProviderError.http(status: 404, body: "model not found"))
            }
        }
    }
    func models() async throws -> [String] { offered }
}

@MainActor
@Suite("A retired default model is replaced", .serialized)
struct RetiredModelTests {
    @Test func checkingAKeyMovesTheProviderToAModelItOffers() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel.offline(store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
                             secrets: MemorySecrets.keyed) { _, _ in RotatingProvider(offered: ["gemini-3.8-flash"]) }
        let gemini = try #require(model.providers.first { $0.name == "Gemini" })
        #expect(await model.checkConnection(gemini.id) == nil)
        #expect(model.provider(gemini.id)?.defaultModel == "gemini-3.8-flash")
    }
}

@Suite("Reasoning effort")
struct ReasoningEffortTests {
    private func body(_ url: String, _ effort: ReasoningEffort) throws -> [String: Any] {
        let request = try OpenAICompatibleProvider(baseURL: URL(string: url)!, apiKey: "k")
            .makeRequest(model: "m", turns: [ChatTurn(role: .user, content: "hi")], effort: effort)
        return try #require(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
    }

    @Test func automaticSendsNothing() throws {
        let sent = try body("https://api.openai.com/v1", .automatic)
        #expect(sent["reasoning_effort"] == nil && sent["thinking"] == nil)
    }

    @Test func openAIStyleProvidersGetTheStandardField() throws {
        #expect(try body("https://api.openai.com/v1", .high)["reasoning_effort"] as? String == "high")
        #expect(try body("https://generativelanguage.googleapis.com/v1beta/openai", .low)["reasoning_effort"] as? String == "low")
    }

    @Test func anthropicGetsAThinkingBudget() throws {
        let thinking = try #require(try body("https://api.anthropic.com/v1", .medium)["thinking"] as? [String: Any])
        #expect(thinking["type"] as? String == "enabled")
        #expect((thinking["budget_tokens"] as? Int ?? 0) > 1024)
    }

    @Test func onlyProvidersThatTakeItOfferIt() {
        let presets = ProviderConfig.presets()
        func offers(_ name: String) -> Bool { presets.first { $0.name == name }?.takesReasoningEffort == true }
        #expect(offers("OpenAI") && offers("Anthropic") && offers("Gemini") && offers("xAI"))
        #expect(!offers("DeepSeek") && !offers("Claude Code"))
    }

    @Test func aTeammateWithoutOneDecodesAsAutomatic() throws {
        let agent = Agent(name: "A", providerID: UUID(), model: "m")
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(agent)) as! [String: Any]
        json.removeValue(forKey: "reasoningEffort")
        let decoded = try JSONDecoder().decode(Agent.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.reasoningEffort == .automatic)
    }
}
