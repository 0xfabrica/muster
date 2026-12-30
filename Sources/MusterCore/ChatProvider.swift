import Foundation

/// A picture going to the model with a turn, already made small enough to send.
public struct TurnImage: Equatable, Sendable {
    public var mediaType: String
    public var data: Data

    public init(mediaType: String, data: Data) {
        self.mediaType = mediaType
        self.data = data
    }

    public var dataURL: String { "data:\(mediaType);base64,\(data.base64EncodedString())" }
}

/// One message as the provider sees it, in the chat completions format.
public struct ChatTurn: Encodable, Equatable, Sendable {
    public var role: Role
    public var content: String?
    /// Set on an assistant turn that asked for tools.
    public var toolCalls: [ToolCall]
    /// Set on a tool turn: which call this is the result of.
    public var toolCallID: String?
    /// The pictures the person sent with this turn, as files. Muster turns them into `images`
    /// for a brain that sees, or into a line saying they are there for one that does not.
    public var pictures: [Reference] = []
    /// What the model is shown.
    public var images: [TurnImage] = []
    /// When non-nil, `images` are transient desktop captures authorized ONLY for this provider.
    /// Cleared immediately after use and never forwarded to a backup/different provider (Phase 5).
    public var transientImageProvider: String? = nil
    /// Stable provider configuration ID authorized to receive transient desktop capture images.
    public var transientImageProviderID: UUID? = nil
    /// Crew-wide takeover epoch when transient desktop capture images were authorized; if takeover
    /// occurs before the turn is sent to the provider, the images are stripped.
    public var transientImageTakeoverEpoch: UInt64? = nil

    public init(role: Role, content: String?, toolCalls: [ToolCall] = [], toolCallID: String? = nil) {
        self.role = role
        self.content = content
        self.toolCalls = toolCalls
        self.toolCallID = toolCallID
    }

    public static func toolResult(
        for call: ToolCall,
        _ content: String,
        images: [TurnImage] = [],
        authorizedProvider: String? = nil,
        authorizedProviderID: UUID? = nil,
        captureTakeoverEpoch: UInt64? = nil
    ) -> ChatTurn {
        var turn = ChatTurn(role: .tool, content: content, toolCallID: call.id)
        turn.images = images
        turn.transientImageProvider = authorizedProvider
        turn.transientImageProviderID = authorizedProviderID
        turn.transientImageTakeoverEpoch = captureTakeoverEpoch
        return turn
    }

    private enum CodingKeys: String, CodingKey {
        case role, content
        case toolCalls = "tool_calls"
        case toolCallID = "tool_call_id"
    }

    private struct TextPart: Encodable {
        var type = "text"
        let text: String
    }

    private struct ImagePart: Encodable {
        struct URLValue: Encodable { let url: String }
        var type = "image_url"
        let image_url: URLValue
    }

    private struct WireCall: Encodable {
        struct Function: Encodable { let name: String; let arguments: String }
        let id: String
        let type = "function"
        let function: Function
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(role, forKey: .role)
        if images.isEmpty {
            // Assistant turns that only call tools carry an explicit null, as the format expects.
            try container.encode(content, forKey: .content)
        } else {
            var parts = container.nestedUnkeyedContainer(forKey: .content)
            if let content, !content.isEmpty { try parts.encode(TextPart(text: content)) }
            for image in images { try parts.encode(ImagePart(image_url: .init(url: image.dataURL))) }
        }
        if !toolCalls.isEmpty {
            try container.encode(
                toolCalls.map { WireCall(id: $0.id, function: .init(name: $0.name, arguments: $0.arguments)) },
                forKey: .toolCalls
            )
        }
        try container.encodeIfPresent(toolCallID, forKey: .toolCallID)
    }
}

public struct ToolCall: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    /// JSON text, exactly as the model wrote it.
    public var arguments: String

    public init(id: String, name: String, arguments: String) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

/// A function the model may call, described with a JSON Schema.
public struct ToolSpec: Equatable, Sendable {
    public var name: String
    public var description: String
    public var parameters: JSONValue
    /// Whether calls to this read-only tool may run alongside adjacent read-only calls.
    public let mayRunInParallel: Bool

    public init(name: String, description: String, parameters: JSONValue, mayRunInParallel: Bool = false) {
        self.name = name
        self.description = description
        self.parameters = parameters
        self.mayRunInParallel = mayRunInParallel
    }
}

extension JSONEncoder {
    /// For what goes to a model. Dictionaries come out in a different order in every launch, and a
    /// provider's prompt cache only matches the same bytes: with sorted keys, the tools and the
    /// conversation of before a relaunch are still the ones it knows.
    public static var request: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}

public indirect enum JSONValue: Codable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .string(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .bool(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else { self = .object(try container.decode([String: JSONValue].self)) }
    }
}

public enum StreamEvent: Equatable, Sendable {
    case text(String)
    /// The model reasoning before it answers (DeepSeek's `reasoning_content`, Claude's thinking).
    /// Kept on the reply for the person to read apart from the answer; never sent back.
    case thinking(String)
    /// How much of the plan's current window is used (0...1) and when it resets, as a tool on
    /// the person's own sign-in reports it. Never sent to a model.
    /// `weekly` is the longer window's share, when the plan reports one, and when it resets.
    case planUsage(used: Double, resetsAt: Date?, weekly: Double? = nil, weeklyResetsAt: Date? = nil)
    /// What the answer cost, as the provider counted it; sent once, at the end.
    case usage(TokenUsage)
    /// A finished tool call, emitted once all of its fragments have arrived.
    case toolCall(ToolCall)
    /// A tool step carried out by a local CLI brain (Claude Code, Codex, OpenCode) in `.ownTools`
    /// mode, surfaced in the chat so the person sees live progress instead of an opaque spinner.
    case localTool(name: String, detail: String)
}

/// Parses model lists from any OpenAI-compatible, ChatGPT, Gemini, or Ollama endpoint, keeping
/// only usable chat/reasoning models and ordering newest-first when timestamps are present.
public enum ProviderModels {
    private static let nonChatSubstrings = [
        "embedding", "whisper", "tts", "dall-e", "moderation", "babbage", "davinci",
        "sora", "imagen", "veo-", "aqa", "gpt-image", "chatgpt-image", "grok-2-image",
        "grok-imagine", "gpt-realtime", "gpt-audio", "transcribe", "rerank", "guard",
        "speech", "audio-preview", "realtime-preview",
    ]

    public static func isChatModel(_ id: String) -> Bool {
        let lower = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        return !nonChatSubstrings.contains { lower.contains($0) }
    }

    public static func parseChatModels(from data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        var raw: [(id: String, created: Double?)] = []

        if let items = json["data"] as? [[String: Any]] {
            for item in items {
                guard let id = item["id"] as? String else { continue }
                let created = (item["created"] as? Double) ?? (item["created"] as? Int).map(Double.init)
                raw.append((clean(id), created))
            }
            // Sort newest-first only when multiple distinct timestamps exist (OpenAI, xAI, Groq, etc.).
            let timestamps = Set(raw.compactMap(\.created))
            if timestamps.count > 1 {
                raw.sort { ($0.created ?? 0) > ($1.created ?? 0) }
            }
        } else if let items = json["models"] as? [[String: Any]] {
            for item in items {
                if let visibility = item["visibility"] as? String, visibility != "list" { continue }
                let id = (item["slug"] as? String) ?? (item["id"] as? String) ?? (item["name"] as? String)
                if let id { raw.append((clean(id), nil)) }
            }
        }

        var seen = Set<String>()
        return raw.map(\.id).filter { isChatModel($0) && seen.insert($0).inserted }
    }

    private static func clean(_ id: String) -> String {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("models/") ? String(trimmed.dropFirst(7)) : trimmed
    }
}

public protocol ChatProvider: Sendable {
    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error>
    /// The same, thinking as hard as `effort` asks where the provider lets it be set.
    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec], effort: ReasoningEffort) -> AsyncThrowingStream<StreamEvent, Error>
    /// The model names the provider offers now, when it can say. Empty when it cannot.
    func models() async throws -> [String]
}

extension ChatProvider {
    public func models() async throws -> [String] { [] }

    /// Providers that cannot set it answer as they always do.
    public func stream(model: String, turns: [ChatTurn], tools: [ToolSpec], effort: ReasoningEffort) -> AsyncThrowingStream<StreamEvent, Error> {
        stream(model: model, turns: turns, tools: tools)
    }

    public func stream(model: String, turns: [ChatTurn]) -> AsyncThrowingStream<StreamEvent, Error> {
        stream(model: model, turns: turns, tools: [])
    }
}

/// Choosing a chat model from what a provider lists.
public enum ModelChoice {
    /// Not for chatting: speech, pictures, embeddings, moderation.
    private static let notChat = ["embed", "tts", "audio", "image", "vision", "whisper", "moderation", "guard", "transcribe", "realtime"]

    /// The newest chat model whose name holds `hint`, else the first chat model at all.
    /// Gemini lists names as `models/…`; the prefix goes.
    public static func pick(from ids: [String], hint: String) -> String? {
        let chat = ids
            .map { $0.hasPrefix("models/") ? String($0.dropFirst("models/".count)) : $0 }
            .filter { id in !notChat.contains { id.localizedCaseInsensitiveContains($0) } }
        let matching = hint.isEmpty ? [] : chat.filter { $0.localizedCaseInsensitiveContains(hint) }
        if let best = matching.max(by: { $0.compare($1, options: .numeric) == .orderedAscending }) { return best }
        return chat.first
    }
}

public enum ProviderError: Error, Equatable, LocalizedError {
    case invalidResponse
    case http(status: Int, body: String)
    case stream(String)

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            "The provider sent something that is not an HTTP response."
        case let .http(status, body):
            "The provider answered \(status). \(body)"
        case let .stream(message):
            "The provider stopped with an error: \(message)"
        }
    }
}

/// POST {baseURL}/chat/completions with `stream: true`, read server-sent events.
public struct OpenAICompatibleProvider: ChatProvider {
    public let baseURL: URL
    public let apiKey: String?
    let session: URLSession

    public init(baseURL: URL, apiKey: String?, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.session = session
    }

    struct Body: Encodable {
        struct Tool: Encodable {
            struct Function: Encodable {
                let name: String
                let description: String
                let parameters: JSONValue
            }
            let type = "function"
            let function: Function
        }

        struct Thinking: Encodable {
            let type = "enabled"
            let budget_tokens: Int
        }

        let model: String
        let messages: [ChatTurn]
        let stream: Bool
        /// Left out entirely when empty: some endpoints reject `"tools": []`.
        let tools: [Tool]?
        /// Left out unless the person chose one; Anthropic takes a thinking budget instead.
        var reasoning_effort: String?
        var thinking: Thinking?
        /// Anthropic requires `max_tokens > thinking.budget_tokens` when thinking is enabled.
        var max_tokens: Int?
        struct StreamOptions: Encodable { let include_usage = true }
        /// Asks for the token count at the end of the stream, where the server takes the option.
        var stream_options: StreamOptions?
    }

    /// Servers known to take `stream_options`. An unknown one is not asked: a strict server would
    /// refuse the whole request for one field it does not know.
    static func reportsUsage(_ url: URL) -> Bool {
        let host = url.host()?.lowercased() ?? ""
        let known = ["openai.com", "deepseek.com", "x.ai", "anthropic.com", "googleapis.com", "groq.com",
                     "openrouter.ai", "moonshot.ai", "moonshot.cn", "aliyuncs.com"]
        return known.contains { host == $0 || host.hasSuffix("." + $0) } || url.port == 11434
    }

    /// GET {baseURL}/models, the list every OpenAI-compatible endpoint keeps.
    public func models() async throws -> [String] {
        var request = URLRequest(url: baseURL.appendingPathComponent("models"))
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        if let (data, response) = try? await session.data(for: request),
           let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
            let parsed = ProviderModels.parseChatModels(from: data)
            if !parsed.isEmpty { return parsed }
        }
        // Ollama older builds serve local models at /api/tags instead of /v1/models.
        if baseURL.port == 11434,
           let tagsURL = URL(string: "\(baseURL.scheme ?? "http")://\(baseURL.host() ?? "127.0.0.1"):11434/api/tags") {
            let (data, response) = try await session.data(for: URLRequest(url: tagsURL))
            if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                return ProviderModels.parseChatModels(from: data)
            }
        }
        return []
    }

    public func makeRequest(
        model: String, turns: [ChatTurn], tools: [ToolSpec] = [], effort: ReasoningEffort = .automatic,
        reasoningNone: Bool = false
    ) throws -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent("chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if let apiKey, !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        let wireTools = tools.map {
            Body.Tool(function: .init(name: $0.name, description: $0.description, parameters: $0.parameters))
        }
        var body = Body(model: model, messages: turns, stream: true, tools: wireTools.isEmpty ? nil : wireTools)
        if Self.reportsUsage(baseURL) { body.stream_options = .init() }
        if reasoningNone {
            // Some OpenAI models default to an effort that refuses tools on this route; the
            // server asks for "none" by name. Omitting the field is not the same thing.
            body.reasoning_effort = "none"
        } else if effort != .automatic {
            if baseURL.host()?.hasSuffix("anthropic.com") == true, let budget = effort.thinkingBudget {
                body.thinking = .init(budget_tokens: budget)
                body.max_tokens = max(budget + 4_096, 8_192)
            } else {
                body.reasoning_effort = effort.rawValue
            }
        }
        request.httpBody = try JSONEncoder.request.encode(body)
        return request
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
                } catch let error as ProviderError where Self.refusesEffortWithTools(error) {
                    // Some OpenAI models refuse function tools beside a reasoning effort on
                    // /v1/chat/completions. They may refuse even when Muster left the field out and
                    // the model defaulted to one, so the retry says "none" by name.
                    do {
                        try await send(
                            model: model, turns: turns, tools: tools, effort: .automatic, reasoningNone: true
                        ) {
                            continuation.yield($0)
                        }
                    } catch {
                        continuation.finish(throwing: error)
                        return
                    }
                } catch let error as ProviderError where effort != .automatic && Self.refusesReasoningOption(error) {
                    // Models like grok-4 reject explicit reasoning_effort/thinking fields on 400;
                    // retry once with the field omitted instead of failing the turn.
                    do {
                        try await send(
                            model: model, turns: turns, tools: tools, effort: .automatic, reasoningNone: false
                        ) {
                            continuation.yield($0)
                        }
                    } catch {
                        continuation.finish(throwing: error)
                        return
                    }
                } catch {
                    continuation.finish(throwing: error)
                    return
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// One request's events, until its stream ends. An HTTP error is thrown before any event.
    private func send(
        model: String, turns: [ChatTurn], tools: [ToolSpec], effort: ReasoningEffort,
        reasoningNone: Bool = false, yield: (StreamEvent) -> Void
    ) async throws {
        let request = try makeRequest(
            model: model, turns: turns, tools: tools, effort: effort, reasoningNone: reasoningNone
        )
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.invalidResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            var body = ""
            for try await line in bytes.lines {
                body += line
                if body.count > 2_000 { break }
            }
            throw ProviderError.http(status: http.statusCode, body: body)
        }
        var calls = ToolCallAssembler()
        func flushCalls() {
            for call in calls.drain() { yield(.toolCall(call)) }
        }
        reading: for try await line in bytes.lines {
            for event in ServerSentEvents.parse(line) {
                switch event {
                case let .delta(text):
                    yield(.text(text))
                case let .reasoning(text):
                    yield(.thinking(text))
                case let .toolCallFragment(fragment):
                    calls.add(fragment)
                case .finished:
                    flushCalls()
                case .done:
                    break reading
                case let .error(message):
                    throw ProviderError.stream(message)
                case let .usage(count):
                    yield(.usage(count))
                }
            }
        }
        flushCalls()
    }

    /// The refusal some OpenAI models give when function tools and a reasoning effort meet on the
    /// chat route: `/v1/responses`, or no effort. We can answer without the effort.
    static func refusesEffortWithTools(_ error: ProviderError) -> Bool {
        guard case let .http(status, body) = error, status == 400 else { return false }
        let text = body.lowercased()
        return text.contains("reasoning_effort") && text.contains("not supported") && text.contains("tools")
    }

    /// Refusal when a model does not accept an explicit `reasoning_effort` or `thinking` parameter.
    static func refusesReasoningOption(_ error: ProviderError) -> Bool {
        guard case let .http(status, body) = error, status == 400 else { return false }
        let text = body.lowercased()
        return text.contains("reasoning_effort") || text.contains("thinking")
    }
}

/// Tool calls arrive in pieces (id and name first, then the arguments a few characters at a
/// time), keyed by index. This puts them back together.
public struct ToolCallAssembler: Sendable {
    private var parts: [Int: (id: String, name: String, arguments: String)] = [:]
    /// Maps a wire index to its most recently allocated slot, so providers that omit `index`
    /// (always 0) on parallel tool calls with distinct IDs do not merge them into one call.
    private var slots: [Int: Int] = [:]

    public init() {}

    public mutating func add(_ fragment: ServerSentEvents.ToolCallFragment) {
        var slot = slots[fragment.index] ?? fragment.index
        if let id = fragment.id, !id.isEmpty,
           let existing = parts[slot], !existing.id.isEmpty, existing.id != id {
            slot = (parts.keys.max() ?? -1) + 1
        }
        slots[fragment.index] = slot
        var part = parts[slot] ?? (id: "", name: "", arguments: "")
        if let id = fragment.id, !id.isEmpty { part.id = id }
        if let name = fragment.name, !name.isEmpty { part.name += name }
        part.arguments += fragment.arguments ?? ""
        parts[slot] = part
    }

    /// The finished calls, in order, and a clean slate.
    public mutating func drain() -> [ToolCall] {
        defer {
            parts.removeAll()
            slots.removeAll()
        }
        return parts.sorted { $0.key < $1.key }.map { index, part in
            ToolCall(id: part.id.isEmpty ? "call_\(index)" : part.id, name: part.name, arguments: part.arguments)
        }
    }
}

public enum ServerSentEvents {
    public struct ToolCallFragment: Equatable, Sendable {
        public var index: Int
        public var id: String?
        public var name: String?
        public var arguments: String?

        public init(index: Int, id: String?, name: String?, arguments: String?) {
            self.index = index
            self.id = id
            self.name = name
            self.arguments = arguments
        }
    }

    public enum Event: Equatable {
        case delta(String)
        case reasoning(String)
        case toolCallFragment(ToolCallFragment)
        /// The choice ended (`finish_reason`): pending tool calls are complete.
        case finished
        case done
        case error(String)
        /// The provider's count for the whole answer.
        case usage(TokenUsage)
    }

    struct Chunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable {
                struct Call: Decodable {
                    struct Function: Decodable { let name: String?; let arguments: String? }
                    let index: Int?
                    let id: String?
                    let function: Function?
                }
                let content: String?
                let toolCalls: [Call]?
                /// DeepSeek and most compatible servers; some routers call it `reasoning`.
                let reasoningContent: String?
                let reasoning: String?
                enum CodingKeys: String, CodingKey {
                    case content, reasoning
                    case toolCalls = "tool_calls"
                    case reasoningContent = "reasoning_content"
                }
            }
            let delta: Delta?
            let finishReason: String?
            enum CodingKeys: String, CodingKey {
                case delta
                case finishReason = "finish_reason"
            }
        }

        struct Failure: Decodable { let message: String? }
        struct Usage: Decodable {
            struct InputDetails: Decodable {
                let cachedTokens: Int?
                enum CodingKeys: String, CodingKey { case cachedTokens = "cached_tokens" }
            }
            struct OutputDetails: Decodable {
                let reasoningTokens: Int?
                enum CodingKeys: String, CodingKey { case reasoningTokens = "reasoning_tokens" }
            }
            let promptTokens: Int?
            let completionTokens: Int?
            let promptTokensDetails: InputDetails?
            let completionTokensDetails: OutputDetails?
            /// DeepSeek's name for the cached part.
            let promptCacheHitTokens: Int?
            enum CodingKeys: String, CodingKey {
                case promptTokens = "prompt_tokens"
                case completionTokens = "completion_tokens"
                case promptTokensDetails = "prompt_tokens_details"
                case completionTokensDetails = "completion_tokens_details"
                case promptCacheHitTokens = "prompt_cache_hit_tokens"
            }
        }
        let choices: [Choice]?
        let error: Failure?
        let usage: Usage?
    }

    /// One line of a chat completions stream, as zero or more events. Comments, keep-alives and
    /// role-only deltas produce none.
    public static func parse(_ line: String) -> [Event] {
        guard line.hasPrefix("data:") else { return [] }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return [.done] }
        guard let data = payload.data(using: .utf8),
              let chunk = try? JSONDecoder().decode(Chunk.self, from: data)
        else { return [] }
        if let failure = chunk.error {
            return [.error(failure.message ?? "unknown error")]
        }
        var events: [Event] = []
        // The count comes in its own chunk at the end, usually with no choices.
        if let usage = chunk.usage, usage.promptTokens != nil || usage.completionTokens != nil {
            events.append(.usage(TokenUsage(
                input: usage.promptTokens ?? 0,
                output: usage.completionTokens ?? 0,
                cached: usage.promptTokensDetails?.cachedTokens ?? usage.promptCacheHitTokens ?? 0,
                reasoning: usage.completionTokensDetails?.reasoningTokens ?? 0
            )))
        }
        guard let choice = chunk.choices?.first else { return events }

        if let thought = choice.delta?.reasoningContent ?? choice.delta?.reasoning, !thought.isEmpty {
            events.append(.reasoning(thought))
        }
        if let text = choice.delta?.content, !text.isEmpty {
            events.append(.delta(text))
        }
        for (position, call) in (choice.delta?.toolCalls ?? []).enumerated() {
            events.append(.toolCallFragment(ToolCallFragment(
                index: call.index ?? position,
                id: call.id,
                name: call.function?.name,
                arguments: call.function?.arguments
            )))
        }
        if let reason = choice.finishReason, !reason.isEmpty {
            events.append(.finished)
        }
        return events
    }
}
