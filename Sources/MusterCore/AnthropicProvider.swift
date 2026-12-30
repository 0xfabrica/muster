import Foundation

/// Native Anthropic `/v1/messages` streaming provider with automatic prompt caching
/// (`cache_control: {"type": "ephemeral"}` on system instructions, the final tool definition, and
/// the latest stable history turn) and native extended thinking.
public struct AnthropicProvider: ChatProvider {
    public static let apiVersion = "2023-06-01"
    public static let defaultMaxTokens = 8_192

    public let baseURL: URL
    public let apiKey: String?
    let session: URLSession

    public init(baseURL: URL, apiKey: String?, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.session = session
    }

    public func models() async throws -> [String] {
        var components = URLComponents(url: baseURL.appendingPathComponent("models"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "limit", value: "100")]
        var request = URLRequest(url: components?.url ?? baseURL.appendingPathComponent("models"))
        if let apiKey, !apiKey.isEmpty {
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        }
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return [] }
        return ProviderModels.parseChatModels(from: data)
    }

    public func makeRequest(
        model: String, turns: [ChatTurn], tools: [ToolSpec] = [], effort: ReasoningEffort = .automatic
    ) throws -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent("messages"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        if let apiKey, !apiKey.isEmpty {
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        }
        request.httpBody = try Self.requestBody(model: model, turns: turns, tools: tools, effort: effort)
        return request
    }

    /// Encodes a `/v1/messages` request with ephemeral prompt-cache breakpoints on system prompt,
    /// tool schemas, and conversation history.
    public static func requestBody(
        model: String, turns: [ChatTurn], tools: [ToolSpec] = [], effort: ReasoningEffort = .automatic
    ) throws -> Data {
        let systemText = turns
            .filter { $0.role == .system }
            .compactMap(\.content)
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")

        var messages = buildMessages(from: turns)
        // Place a history cache breakpoint on the last user message before the final turn (or on
        // the last user message when there are multiple turns) so multi-step coding loops hit cache.
        if messages.count >= 2, let cacheIndex = messages.dropLast().lastIndex(where: { $0.role == "user" }) {
            messages[cacheIndex].markLastBlockCached()
        }

        var wireTools = tools.map { tool in
            WireTool(name: tool.name, description: tool.description, inputSchema: tool.parameters, cacheControl: nil)
        }
        if !wireTools.isEmpty {
            wireTools[wireTools.count - 1].cacheControl = .ephemeral
        }

        let thinkingBudget = effort.thinkingBudget
        let maxTokens = thinkingBudget.map { max($0 + 4_096, defaultMaxTokens) } ?? defaultMaxTokens
        let body = Body(
            model: model,
            maxTokens: maxTokens,
            stream: true,
            system: systemText.isEmpty ? nil : [SystemBlock(text: systemText, cacheControl: .ephemeral)],
            tools: wireTools.isEmpty ? nil : wireTools,
            thinking: thinkingBudget.map { Thinking(budgetTokens: $0) },
            messages: messages
        )
        return try JSONEncoder.request.encode(body)
    }

    /// Translates chat turns into Anthropic's strictly alternating user/assistant messages, merging
    /// consecutive tool results into a single `user` message of `tool_result` blocks.
    private static func buildMessages(from turns: [ChatTurn]) -> [WireMessage] {
        var messages: [WireMessage] = []
        func append(role: String, blocks: [ContentBlock]) {
            guard !blocks.isEmpty else { return }
            if let last = messages.last, last.role == role {
                messages[messages.count - 1].content.append(contentsOf: blocks)
            } else {
                messages.append(WireMessage(role: role, content: blocks))
            }
        }

        for turn in turns {
            switch turn.role {
            case .system:
                continue
            case .user:
                var blocks: [ContentBlock] = []
                if let text = turn.content, !text.isEmpty {
                    blocks.append(.text(text, cached: false))
                }
                for image in turn.images {
                    blocks.append(.image(mediaType: image.mediaType, data: image.data.base64EncodedString()))
                }
                append(role: "user", blocks: blocks)
            case .assistant:
                var blocks: [ContentBlock] = []
                if let text = turn.content, !text.isEmpty {
                    blocks.append(.text(text, cached: false))
                }
                for call in turn.toolCalls {
                    let parsed = (try? JSONDecoder().decode(JSONValue.self, from: Data(call.arguments.utf8)))
                        ?? .object([:])
                    let objectInput: JSONValue = if case .object = parsed { parsed } else { .object([:]) }
                    blocks.append(.toolUse(id: call.id, name: call.name, input: objectInput))
                }
                append(role: "assistant", blocks: blocks)
            case .tool:
                append(role: "user", blocks: [.toolResult(
                    id: turn.toolCallID ?? "",
                    content: turn.content ?? "",
                    images: turn.images,
                    cached: false
                )])
            }
        }
        return messages
    }

    public func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        stream(model: model, turns: turns, tools: tools, effort: .automatic)
    }

    public func stream(model: String, turns: [ChatTurn], tools: [ToolSpec], effort: ReasoningEffort) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await send(model: model, turns: turns, tools: tools, effort: effort) {
                        continuation.yield($0)
                    }
                    continuation.finish()
                } catch let error as ProviderError where effort != .automatic && Self.refusesThinking(error) {
                    do {
                        try await send(model: model, turns: turns, tools: tools, effort: .automatic) {
                            continuation.yield($0)
                        }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func send(
        model: String, turns: [ChatTurn], tools: [ToolSpec], effort: ReasoningEffort,
        yield: (StreamEvent) -> Void
    ) async throws {
        let request = try makeRequest(model: model, turns: turns, tools: tools, effort: effort)
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw ProviderError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            var body = ""
            for try await line in bytes.lines {
                body += line
                if body.count > 2_000 { break }
            }
            throw ProviderError.http(status: http.statusCode, body: body)
        }

        var parser = AnthropicSSEParser()
        for try await line in bytes.lines {
            for event in try parser.parse(line) {
                yield(event)
            }
        }
        for event in parser.finish() {
            yield(event)
        }
    }

    private static func refusesThinking(_ error: ProviderError) -> Bool {
        guard case let .http(status, body) = error, status == 400 else { return false }
        let lower = body.lowercased()
        return lower.contains("thinking") || lower.contains("budget_tokens")
    }

    // MARK: - Wire types

    private struct CacheControl: Encodable {
        let type = "ephemeral"
        static let ephemeral = CacheControl()
    }

    private struct SystemBlock: Encodable {
        let type = "text"
        let text: String
        let cacheControl: CacheControl?

        enum CodingKeys: String, CodingKey {
            case type, text
            case cacheControl = "cache_control"
        }
    }

    private struct WireTool: Encodable {
        let name: String
        let description: String
        let inputSchema: JSONValue
        var cacheControl: CacheControl?

        enum CodingKeys: String, CodingKey {
            case name, description
            case inputSchema = "input_schema"
            case cacheControl = "cache_control"
        }
    }

    private struct Thinking: Encodable {
        let type = "enabled"
        let budgetTokens: Int

        enum CodingKeys: String, CodingKey {
            case type
            case budgetTokens = "budget_tokens"
        }
    }

    private struct Body: Encodable {
        let model: String
        let maxTokens: Int
        let stream: Bool
        let system: [SystemBlock]?
        let tools: [WireTool]?
        let thinking: Thinking?
        let messages: [WireMessage]

        enum CodingKeys: String, CodingKey {
            case model, stream, system, tools, thinking, messages
            case maxTokens = "max_tokens"
        }
    }

    private struct WireMessage: Encodable {
        let role: String
        var content: [ContentBlock]

        mutating func markLastBlockCached() {
            guard !content.isEmpty else { return }
            let last = content.count - 1
            switch content[last] {
            case let .text(text, _):
                content[last] = .text(text, cached: true)
            case let .toolResult(id, text, images, _):
                content[last] = .toolResult(id: id, content: text, images: images, cached: true)
            case .image, .toolUse:
                break
            }
        }
    }

    private enum ContentBlock: Encodable {
        case text(String, cached: Bool)
        case image(mediaType: String, data: String)
        case toolUse(id: String, name: String, input: JSONValue)
        case toolResult(id: String, content: String, images: [TurnImage], cached: Bool)

        enum CodingKeys: String, CodingKey {
            case type, text, source, id, name, input, content
            case toolUseID = "tool_use_id"
            case cacheControl = "cache_control"
        }

        private struct ImageSource: Encodable {
            let type = "base64"
            let mediaType: String
            let data: String
            enum CodingKeys: String, CodingKey {
                case type, data
                case mediaType = "media_type"
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case let .text(text, cached):
                try container.encode("text", forKey: .type)
                try container.encode(text, forKey: .text)
                if cached { try container.encode(CacheControl.ephemeral, forKey: .cacheControl) }
            case let .image(mediaType, data):
                try container.encode("image", forKey: .type)
                try container.encode(ImageSource(mediaType: mediaType, data: data), forKey: .source)
            case let .toolUse(id, name, input):
                try container.encode("tool_use", forKey: .type)
                try container.encode(id, forKey: .id)
                try container.encode(name, forKey: .name)
                try container.encode(input, forKey: .input)
            case let .toolResult(id, content, images, cached):
                try container.encode("tool_result", forKey: .type)
                try container.encode(id, forKey: .toolUseID)
                if images.isEmpty {
                    try container.encode(content, forKey: .content)
                } else {
                    var parts: [ContentBlock] = []
                    if !content.isEmpty { parts.append(.text(content, cached: false)) }
                    for image in images {
                        parts.append(.image(mediaType: image.mediaType, data: image.data.base64EncodedString()))
                    }
                    try container.encode(parts, forKey: .content)
                }
                if cached { try container.encode(CacheControl.ephemeral, forKey: .cacheControl) }
            }
        }
    }
}

/// Stateful parser for Anthropic `/v1/messages` SSE streams.
public struct AnthropicSSEParser: Sendable {
    private struct ActiveTool {
        var id: String
        var name: String
        var json: String
    }

    private var activeTools: [Int: ActiveTool] = [:]
    private var inputTokens = 0
    private var cachedTokens = 0
    private var outputTokens = 0
    private var usageEmitted = false

    public init() {}

    public mutating func parse(_ line: String) throws -> [StreamEvent] {
        guard line.hasPrefix("data:") else { return [] }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard !payload.isEmpty, payload != "[DONE]",
              let data = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String
        else { return [] }

        switch type {
        case "message_start":
            if let message = json["message"] as? [String: Any],
               let usage = message["usage"] as? [String: Any] {
                let base = usage["input_tokens"] as? Int ?? 0
                let cacheRead = usage["cache_read_input_tokens"] as? Int ?? 0
                let cacheWrite = usage["cache_creation_input_tokens"] as? Int ?? 0
                inputTokens = base + cacheRead + cacheWrite
                cachedTokens = cacheRead
                outputTokens = max(outputTokens, usage["output_tokens"] as? Int ?? 0)
            }
            return []

        case "content_block_start":
            guard let index = json["index"] as? Int,
                  let block = json["content_block"] as? [String: Any],
                  block["type"] as? String == "tool_use"
            else { return [] }
            let id = block["id"] as? String ?? "tool_\(index)"
            let name = block["name"] as? String ?? ""
            var initial = ""
            if let input = block["input"] as? [String: Any], !input.isEmpty,
               let encoded = try? JSONSerialization.data(withJSONObject: input),
               let text = String(data: encoded, encoding: .utf8) {
                initial = text
            }
            activeTools[index] = ActiveTool(id: id, name: name, json: initial)
            return []

        case "content_block_delta":
            guard let delta = json["delta"] as? [String: Any],
                  let deltaType = delta["type"] as? String
            else { return [] }
            switch deltaType {
            case "text_delta":
                if let text = delta["text"] as? String, !text.isEmpty { return [.text(text)] }
            case "thinking_delta":
                if let thought = delta["thinking"] as? String, !thought.isEmpty { return [.thinking(thought)] }
            case "input_json_delta":
                if let index = json["index"] as? Int,
                   let partial = delta["partial_json"] as? String,
                   var tool = activeTools[index] {
                    tool.json += partial
                    activeTools[index] = tool
                }
            default:
                break
            }
            return []

        case "content_block_stop":
            guard let index = json["index"] as? Int,
                  let tool = activeTools.removeValue(forKey: index),
                  !tool.name.isEmpty
            else { return [] }
            let arguments = tool.json.trimmingCharacters(in: .whitespacesAndNewlines)
            return [.toolCall(ToolCall(id: tool.id, name: tool.name, arguments: arguments.isEmpty ? "{}" : arguments))]

        case "message_delta":
            if let usage = json["usage"] as? [String: Any] {
                if let output = usage["output_tokens"] as? Int { outputTokens = max(outputTokens, output) }
                if let input = usage["input_tokens"] as? Int, input > 0 { inputTokens = max(inputTokens, input) }
                if let cacheRead = usage["cache_read_input_tokens"] as? Int, cacheRead > 0 { cachedTokens = max(cachedTokens, cacheRead) }
            }
            return []

        case "message_stop":
            return emitUsageIfNeeded()

        case "error":
            let error = json["error"] as? [String: Any]
            let message = (error?["message"] as? String) ?? (error?["type"] as? String) ?? "Anthropic stream error."
            throw ProviderError.stream(message)

        default:
            return []
        }
    }

    public mutating func finish() -> [StreamEvent] {
        var events: [StreamEvent] = []
        for index in activeTools.keys.sorted() {
            if let tool = activeTools.removeValue(forKey: index), !tool.name.isEmpty {
                let arguments = tool.json.trimmingCharacters(in: .whitespacesAndNewlines)
                events.append(.toolCall(ToolCall(id: tool.id, name: tool.name, arguments: arguments.isEmpty ? "{}" : arguments)))
            }
        }
        events.append(contentsOf: emitUsageIfNeeded())
        return events
    }

    private mutating func emitUsageIfNeeded() -> [StreamEvent] {
        guard !usageEmitted, inputTokens > 0 || outputTokens > 0 else { return [] }
        usageEmitted = true
        return [.usage(TokenUsage(input: inputTokens, output: outputTokens, cached: cachedTokens, reasoning: 0))]
    }
}
