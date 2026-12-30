import Foundation

/// Optional low-latency multimodal Realtime voice & vision transports and honest brain capability
/// evaluation for Muster Live (Spec 0005, ADR 0060).
///
/// Uses ONLY documented public APIs with the user's own API key and explicit informed consent:
/// - OpenAI Realtime WebSocket API (`wss://api.openai.com/v1/realtime`, PCM16 audio + tool calls)
/// - Google Gemini Live WebSocket API (`wss://generativelanguage.googleapis.com/...BidiGenerateContent`,
///   PCM16 audio + opt-in throttled JPEG vision frames + tool calls)
/// Never assumes ChatGPT plan OAuth authorizes Realtime, never assumes local CLIs expose Muster
/// tools, and never silently switches providers, credentials, or cost.

// MARK: Capability evaluation

public enum LiveRealtimeKind: String, Equatable, Hashable, Sendable {
    case openAIRealtime
    case geminiLive

    public var displayName: String {
        switch self {
        case .openAIRealtime: "OpenAI Realtime"
        case .geminiLive: "Gemini Live"
        }
    }
}

public enum LiveRealtimeCapability: Equatable, Sendable {
    case supported(
        providerName: String,
        endpointHost: String,
        model: String,
        kind: LiveRealtimeKind,
        supportsLiveVision: Bool
    )
    case unsupported(reason: String, localFallbackSummary: String)

    public var isSupported: Bool {
        if case .supported = self { return true }
        return false
    }

    public var supportsLiveVision: Bool {
        if case let .supported(_, _, _, _, vision) = self { return vision }
        return false
    }

    /// True when the configured Realtime provider supports continuous multimodal video streaming
    /// (`image/jpeg` screen & optional camera frames) inside an opted-in Full Live / Drive session
    /// (ADR 0061). Standard Live (`allowFullLiveDrive == false`) keeps continuous vision disabled.
    public var supportsFullLiveVision: Bool {
        if case let .supported(_, _, _, kind, _) = self {
            return kind == .geminiLive
        }
        return false
    }

    /// Evaluates whether `agent`'s configured provider supports a documented public Realtime API.
    public static func evaluate(
        provider: ProviderConfig?,
        hasAPIKey: Bool,
        isSignedInChatGPT: Bool,
        offersMusterTools: Bool
    ) -> LiveRealtimeCapability {
        guard let provider else {
            return .unsupported(
                reason: "This teammate has no configured brain.",
                localFallbackSummary: "Local app switching works immediately. Pick a brain in teammate settings for complex tasks."
            )
        }
        if provider.id == ChatGPTPlan.providerID {
            let statusNote = isSignedInChatGPT
                ? "Local app switching, on-device speech and your ChatGPT plan brain work here."
                : "Local app switching works here. Sign in to ChatGPT in Settings for complex tasks."
            return .unsupported(
                reason: "ChatGPT plan sign-in does not authorize the public Realtime WebSocket API.",
                localFallbackSummary: "\(statusNote) Switch to an OpenAI or Gemini API key brain for Realtime voice."
            )
        }
        if LocalBrain(providerID: provider.id) != nil {
            let toolsNote = offersMusterTools
                ? "Local app switching and on-device speech work here."
                : "\(provider.name) runs without Muster's desktop tools. Local app switching works immediately; choose an API or ChatGPT plan brain for Mac controls."
            return .unsupported(
                reason: "\(provider.name) does not provide a Realtime WebSocket API.",
                localFallbackSummary: toolsNote
            )
        }
        let host = provider.baseURL.host()?.lowercased() ?? ""
        if host == "api.openai.com" {
            guard hasAPIKey else {
                return .unsupported(
                    reason: "Add your OpenAI API key in Settings to use OpenAI Realtime.",
                    localFallbackSummary: "Local app switching works immediately without a key."
                )
            }
            return .supported(
                providerName: provider.name,
                endpointHost: host,
                model: "gpt-4o-realtime-preview",
                kind: .openAIRealtime,
                supportsLiveVision: false
            )
        }
        if host == "generativelanguage.googleapis.com" {
            guard hasAPIKey else {
                return .unsupported(
                    reason: "Add your Gemini API key in Settings to use Gemini Live (audio + optional live vision).",
                    localFallbackSummary: "Local app switching works immediately without a key."
                )
            }
            return .supported(
                providerName: provider.name,
                endpointHost: host,
                model: "gemini-2.5-flash-native-audio-preview-12-2025",
                kind: .geminiLive,
                // Continuous background vision streaming stays disabled until routed through
                // DesktopSessionController with complete AX coverage, secret exclusion, and
                // per-image/transfer consent (ADR 0058, ADR 0060).
                supportsLiveVision: false
            )
        }
        return .unsupported(
            reason: "\(provider.name) does not expose a compatible Realtime WebSocket API.",
            localFallbackSummary: "Local app switching, on-device speech and \(provider.name) work here."
        )
    }
}

// MARK: Realtime transport contract

public enum LiveRealtimeEvent: Equatable, Sendable {
    case connected
    case userTranscript(String)
    case responseTextDelta(String)
    case responseCompleted(String)
    case audioOutputPCM24kHz(Data)
    case toolCall(id: String, name: String, argumentsJSON: String)
    case interrupted
    case disconnected(reason: String)
}

public protocol LiveRealtimeTransport: AnyObject, Sendable {
    var isConnected: Bool { get }
    func connect(
        endpointHost: String,
        model: String,
        apiKey: String,
        instructions: String,
        enableAudioInput: Bool,
        enableVisionFrames: Bool,
        onEvent: @escaping @Sendable (LiveRealtimeEvent) -> Void
    ) async throws
    func connect(
        endpointHost: String,
        model: String,
        apiKey: String,
        instructions: String,
        enableAudioInput: Bool,
        enableVisionFrames: Bool,
        enableFullLiveDriveTools: Bool,
        enableNativeAudioOutput: Bool,
        onEvent: @escaping @Sendable (LiveRealtimeEvent) -> Void
    ) async throws
    func sendUserText(_ text: String) async throws
    func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async throws
    func sendVisionFrameJPEG(_ jpegData: Data) async throws
    func sendCameraFrameJPEG(_ jpegData: Data) async throws
    func sendToolResult(callID: String, name: String, output: String) async throws
    func cancelActiveResponse() async
    func disconnect()
}

public extension LiveRealtimeTransport {
    func connect(
        endpointHost: String,
        model: String,
        apiKey: String,
        instructions: String,
        enableAudioInput: Bool,
        enableVisionFrames: Bool,
        enableFullLiveDriveTools: Bool,
        enableNativeAudioOutput: Bool,
        onEvent: @escaping @Sendable (LiveRealtimeEvent) -> Void
    ) async throws {
        try await connect(
            endpointHost: endpointHost,
            model: model,
            apiKey: apiKey,
            instructions: instructions,
            enableAudioInput: enableAudioInput,
            enableVisionFrames: enableVisionFrames,
            onEvent: onEvent
        )
    }

    func connect(
        endpointHost: String,
        model: String,
        apiKey: String,
        instructions: String,
        onEvent: @escaping @Sendable (LiveRealtimeEvent) -> Void
    ) async throws {
        try await connect(
            endpointHost: endpointHost,
            model: model,
            apiKey: apiKey,
            instructions: instructions,
            enableAudioInput: true,
            enableVisionFrames: false,
            onEvent: onEvent
        )
    }

    func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async throws {}
    func sendVisionFrameJPEG(_ jpegData: Data) async throws {}
    func sendCameraFrameJPEG(_ jpegData: Data) async throws {
        try await sendVisionFrameJPEG(jpegData)
    }
    func sendToolResult(callID: String, name: String, output: String) async throws {}
}

// MARK: Shared Live tool declarations (fenced by Muster's own permissions on execution)

/// Remote Realtime tool declarations.
/// Standard Live (ADR 0060): `openAITools` and `geminiFunctionDeclarations` expose ONLY `stop_task`.
/// Full Live / Drive (ADR 0061): `openAIFullLiveTools` and `geminiFullLiveFunctionDeclarations`
/// expose guarded Drive, verified `open_app`/`open_url`, and trigger-arming tools ONLY when
/// `allowFullLiveDrive == true` for the active session.
enum LiveRealtimeToolSpecs {
    static var openAITools: [[String: Any]] {
        [
            [
                "type": "function",
                "name": "stop_task",
                "description": "Cancel the teammate's active task immediately while keeping Live listening.",
                "parameters": ["type": "object", "properties": [:]],
            ],
        ]
    }

    static var geminiFunctionDeclarations: [[String: Any]] {
        [
            [
                "name": "stop_task",
                "description": "Cancel the teammate's active task immediately while keeping Live listening.",
                "parameters": ["type": "OBJECT", "properties": [:]],
            ],
        ]
    }

    static var openAIFullLiveTools: [[String: Any]] {
        openAITools + [
            [
                "type": "function",
                "name": "open_app",
                "description": "Open or focus a verified installed macOS application by name (e.g. Safari, Mail, Notes).",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "app": ["type": "string", "description": "Installed macOS app name."],
                    ],
                    "required": ["app"],
                ],
            ],
            [
                "type": "function",
                "name": "open_url",
                "description": "Open a public https:// website in a verified macOS browser.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "url": ["type": "string", "description": "Public https:// URL."],
                        "browser": ["type": "string", "description": "Optional browser name, e.g. Safari."],
                    ],
                    "required": ["url"],
                ],
            ],
            [
                "type": "function",
                "name": "drive_move",
                "description": "Move the physical mouse cursor smoothly to (x, y), in pixels of the latest screen frame (screen points if you have none).",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "x": ["type": "number"],
                        "y": ["type": "number"],
                    ],
                    "required": ["x", "y"],
                ],
            ],
            [
                "type": "function",
                "name": "drive_click",
                "description": "Move the physical cursor to (x, y) and click (left or right, single or double). Coordinates are in pixels of the latest screen frame (screen points if you have none).",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "x": ["type": "number"],
                        "y": ["type": "number"],
                        "button": ["type": "string", "description": "left or right"],
                        "clicks": ["type": "integer", "description": "1 or 2"],
                        "label": ["type": "string", "description": "Short label of what you are clicking."],
                    ],
                    "required": ["x", "y"],
                ],
            ],
            [
                "type": "function",
                "name": "drive_drag",
                "description": "Drag the physical mouse pointer from (from_x, from_y) to (to_x, to_y), in pixels of the latest screen frame (screen points if you have none).",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "from_x": ["type": "number"],
                        "from_y": ["type": "number"],
                        "to_x": ["type": "number"],
                        "to_y": ["type": "number"],
                    ],
                    "required": ["from_x", "from_y", "to_x", "to_y"],
                ],
            ],
            [
                "type": "function",
                "name": "drive_scroll",
                "description": "Scroll by delta_x and delta_y lines at (x, y), in pixels of the latest screen frame (screen points if you have none).",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "x": ["type": "number"],
                        "y": ["type": "number"],
                        "delta_x": ["type": "integer"],
                        "delta_y": ["type": "integer"],
                    ],
                    "required": ["x", "y", "delta_y"],
                ],
            ],
            [
                "type": "function",
                "name": "drive_type",
                "description": "Type Unicode text into the currently focused non-password control.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "text": ["type": "string"],
                    ],
                    "required": ["text"],
                ],
            ],
            [
                "type": "function",
                "name": "drive_key",
                "description": "Press a key or keyboard shortcut (e.g. 'return', 'cmd+l', 'cmd+shift+n').",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "combo": ["type": "string"],
                    ],
                    "required": ["combo"],
                ],
            ],
            [
                "type": "function",
                "name": "arm_trigger_action",
                "description": "Arm a single-shot action (click, key, open_app, open_url, or send_draft) to fire when the user makes a local trigger (finger_snap or thumbs_up).",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "trigger": ["type": "string", "description": "finger_snap or thumbs_up"],
                        "title": ["type": "string", "description": "Short visible description shown in the Live HUD."],
                        "action": ["type": "string", "description": "click, key, open_app, open_url, or send_draft"],
                        "x": ["type": "number"],
                        "y": ["type": "number"],
                        "combo": ["type": "string"],
                        "app": ["type": "string"],
                        "url": ["type": "string"],
                        "ttl_seconds": ["type": "number"],
                    ],
                    "required": ["trigger", "title", "action"],
                ],
            ],
            [
                "type": "function",
                "name": "disarm_trigger_action",
                "description": "Clear any currently armed trigger action.",
                "parameters": ["type": "object", "properties": [:]],
            ],
        ]
    }

    static var geminiFullLiveFunctionDeclarations: [[String: Any]] {
        geminiFunctionDeclarations + [
            [
                "name": "open_app",
                "description": "Open or focus a verified installed macOS application by name (e.g. Safari, Mail, Notes).",
                "parameters": [
                    "type": "OBJECT",
                    "properties": [
                        "app": ["type": "STRING", "description": "Installed macOS app name."],
                    ],
                    "required": ["app"],
                ],
            ],
            [
                "name": "open_url",
                "description": "Open a public https:// website in a verified macOS browser.",
                "parameters": [
                    "type": "OBJECT",
                    "properties": [
                        "url": ["type": "STRING", "description": "Public https:// URL."],
                        "browser": ["type": "STRING", "description": "Optional browser name."],
                    ],
                    "required": ["url"],
                ],
            ],
            [
                "name": "drive_move",
                "description": "Move the physical mouse cursor smoothly to (x, y), in pixels of the latest screen frame (screen points if you have none).",
                "parameters": [
                    "type": "OBJECT",
                    "properties": [
                        "x": ["type": "NUMBER"],
                        "y": ["type": "NUMBER"],
                    ],
                    "required": ["x", "y"],
                ],
            ],
            [
                "name": "drive_click",
                "description": "Move the physical cursor to (x, y) and click (left or right, single or double). Coordinates are in pixels of the latest screen frame (screen points if you have none).",
                "parameters": [
                    "type": "OBJECT",
                    "properties": [
                        "x": ["type": "NUMBER"],
                        "y": ["type": "NUMBER"],
                        "button": ["type": "STRING"],
                        "clicks": ["type": "INTEGER"],
                        "label": ["type": "STRING"],
                    ],
                    "required": ["x", "y"],
                ],
            ],
            [
                "name": "drive_drag",
                "description": "Drag the physical mouse pointer from (from_x, from_y) to (to_x, to_y), in pixels of the latest screen frame (screen points if you have none).",
                "parameters": [
                    "type": "OBJECT",
                    "properties": [
                        "from_x": ["type": "NUMBER"],
                        "from_y": ["type": "NUMBER"],
                        "to_x": ["type": "NUMBER"],
                        "to_y": ["type": "NUMBER"],
                    ],
                    "required": ["from_x", "from_y", "to_x", "to_y"],
                ],
            ],
            [
                "name": "drive_scroll",
                "description": "Scroll by delta_x and delta_y lines at (x, y), in pixels of the latest screen frame (screen points if you have none).",
                "parameters": [
                    "type": "OBJECT",
                    "properties": [
                        "x": ["type": "NUMBER"],
                        "y": ["type": "NUMBER"],
                        "delta_x": ["type": "INTEGER"],
                        "delta_y": ["type": "INTEGER"],
                    ],
                    "required": ["x", "y", "delta_y"],
                ],
            ],
            [
                "name": "drive_type",
                "description": "Type Unicode text into the currently focused non-password control.",
                "parameters": [
                    "type": "OBJECT",
                    "properties": [
                        "text": ["type": "STRING"],
                    ],
                    "required": ["text"],
                ],
            ],
            [
                "name": "drive_key",
                "description": "Press a key or keyboard shortcut (e.g. 'return', 'cmd+l', 'cmd+shift+n').",
                "parameters": [
                    "type": "OBJECT",
                    "properties": [
                        "combo": ["type": "STRING"],
                    ],
                    "required": ["combo"],
                ],
            ],
            [
                "name": "arm_trigger_action",
                "description": "Arm a single-shot action (click, key, open_app, open_url, or send_draft) to fire when the user makes a local trigger (finger_snap or thumbs_up).",
                "parameters": [
                    "type": "OBJECT",
                    "properties": [
                        "trigger": ["type": "STRING"],
                        "title": ["type": "STRING"],
                        "action": ["type": "STRING"],
                        "x": ["type": "NUMBER"],
                        "y": ["type": "NUMBER"],
                        "combo": ["type": "STRING"],
                        "app": ["type": "STRING"],
                        "url": ["type": "STRING"],
                        "ttl_seconds": ["type": "NUMBER"],
                    ],
                    "required": ["trigger", "title", "action"],
                ],
            ],
            [
                "name": "disarm_trigger_action",
                "description": "Clear any currently armed trigger action.",
                "parameters": ["type": "OBJECT", "properties": [:]],
            ],
        ]
    }
}

// MARK: OpenAI Realtime WebSocket client (PCM16 audio + tool calls)

/// Clean-room client for OpenAI's documented public Realtime WebSocket API
/// (`wss://api.openai.com/v1/realtime?model=...`). Connected ONLY after explicit user opt-in
/// (`allowRemoteRealtimeAudio`) and valid user OpenAI API key. Never touches ChatGPT plan OAuth tokens.
public final class OpenAIRealtimeTransport: LiveRealtimeTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let session: URLSession
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var onEvent: (@Sendable (LiveRealtimeEvent) -> Void)?
    private var _connected = false

    public var isConnected: Bool { lock.withLock { _connected } }

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// Pure payload builder for unit-testing OpenAI Realtime wire framing offline.
    public static func buildSessionUpdatePayload(
        instructions: String,
        enableAudioInput: Bool,
        enableFullLiveDriveTools: Bool = false
    ) -> [String: Any] {
        var sessionConfig: [String: Any] = [
            "modalities": ["text"],
            "instructions": instructions,
            "tools": enableFullLiveDriveTools ? LiveRealtimeToolSpecs.openAIFullLiveTools : LiveRealtimeToolSpecs.openAITools,
        ]
        if enableAudioInput {
            sessionConfig["input_audio_format"] = "pcm16"
            sessionConfig["input_audio_transcription"] = ["model": "whisper-1"]
            sessionConfig["turn_detection"] = [
                "type": "server_vad",
                "threshold": 0.5,
                "prefix_padding_ms": 250,
                "silence_duration_ms": 500,
            ]
        }
        return [
            "type": "session.update",
            "session": sessionConfig,
        ]
    }

    public static func buildAudioAppendPayload(pcm16Data: Data) -> [String: Any] {
        [
            "type": "input_audio_buffer.append",
            "audio": pcm16Data.base64EncodedString(),
        ]
    }

    public func connect(
        endpointHost: String,
        model: String,
        apiKey: String,
        instructions: String,
        enableAudioInput: Bool,
        enableVisionFrames: Bool,
        onEvent: @escaping @Sendable (LiveRealtimeEvent) -> Void
    ) async throws {
        try await connect(
            endpointHost: endpointHost,
            model: model,
            apiKey: apiKey,
            instructions: instructions,
            enableAudioInput: enableAudioInput,
            enableVisionFrames: enableVisionFrames,
            enableFullLiveDriveTools: false,
            enableNativeAudioOutput: false,
            onEvent: onEvent
        )
    }

    public func connect(
        endpointHost: String,
        model: String,
        apiKey: String,
        instructions: String,
        enableAudioInput: Bool,
        enableVisionFrames: Bool,
        enableFullLiveDriveTools: Bool,
        enableNativeAudioOutput: Bool,
        onEvent: @escaping @Sendable (LiveRealtimeEvent) -> Void
    ) async throws {
        disconnect()
        guard endpointHost.lowercased() == "api.openai.com", !apiKey.isEmpty else {
            throw URLError(.userAuthenticationRequired)
        }
        var components = URLComponents()
        components.scheme = "wss"
        components.host = endpointHost
        components.path = "/v1/realtime"
        components.queryItems = [URLQueryItem(name: "model", value: model)]
        guard let url = components.url else { throw URLError(.badURL) }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("realtime=v1", forHTTPHeaderField: "OpenAI-Beta")

        let ws = session.webSocketTask(with: request)
        lock.withLock {
            self.webSocketTask = ws
            self.onEvent = onEvent
            self._connected = true
        }
        ws.resume()

        let sessionUpdate = Self.buildSessionUpdatePayload(
            instructions: instructions,
            enableAudioInput: enableAudioInput,
            enableFullLiveDriveTools: enableFullLiveDriveTools
        )
        try await sendJSON(sessionUpdate, over: ws)
        onEvent(.connected)

        let reader = Task<Void, Never> { [weak self] in
            await self?.readLoop(ws)
        }
        lock.withLock { self.receiveTask = reader }
    }

    public func sendUserText(_ text: String) async throws {
        guard let ws = lock.withLock({ _connected ? webSocketTask : nil }) else {
            throw URLError(.networkConnectionLost)
        }
        let itemCreate: [String: Any] = [
            "type": "conversation.item.create",
            "item": [
                "type": "message",
                "role": "user",
                "content": [["type": "input_text", "text": text]],
            ],
        ]
        try await sendJSON(itemCreate, over: ws)
        try await sendJSON(["type": "response.create"], over: ws)
    }

    public func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async throws {
        guard !pcmData.isEmpty, let ws = lock.withLock({ _connected ? webSocketTask : nil }) else { return }
        try await sendJSON(Self.buildAudioAppendPayload(pcm16Data: pcmData), over: ws)
    }

    public func sendToolResult(callID: String, name: String, output: String) async throws {
        guard let ws = lock.withLock({ _connected ? webSocketTask : nil }) else { return }
        let payload: [String: Any] = [
            "type": "conversation.item.create",
            "item": [
                "type": "function_call_output",
                "call_id": callID,
                "output": output,
            ],
        ]
        try await sendJSON(payload, over: ws)
        try await sendJSON(["type": "response.create"], over: ws)
    }

    public func cancelActiveResponse() async {
        guard let ws = lock.withLock({ _connected ? webSocketTask : nil }) else { return }
        try? await sendJSON(["type": "response.cancel"], over: ws)
        let cb = lock.withLock { onEvent }
        cb?(.interrupted)
    }

    public func disconnect() {
        let (ws, reader) = lock.withLock {
            defer {
                self.webSocketTask = nil
                self.receiveTask = nil
                self.onEvent = nil
                self._connected = false
            }
            return (self.webSocketTask, self.receiveTask)
        }
        reader?.cancel()
        ws?.cancel(with: .normalClosure, reason: nil)
    }

    private func sendJSON(_ object: [String: Any], over ws: URLSessionWebSocketTask) async throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        guard let str = String(data: data, encoding: .utf8) else { throw URLError(.cannotParseResponse) }
        try await ws.send(.string(str))
    }

    private func readLoop(_ ws: URLSessionWebSocketTask) async {
        var accumulated = ""
        while !Task.isCancelled {
            do {
                let message = try await ws.receive()
                let raw: String
                switch message {
                case let .string(s): raw = s
                case let .data(d): raw = String(data: d, encoding: .utf8) ?? ""
                @unknown default: continue
                }
                guard let data = raw.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let type = json["type"] as? String else { continue }
                let cb = lock.withLock { onEvent }
                switch type {
                case "input_audio_buffer.speech_started":
                    accumulated = ""
                    cb?(.interrupted)
                case "conversation.item.input_audio_transcription.completed":
                    if let transcript = json["transcript"] as? String, !transcript.isEmpty {
                        cb?(.userTranscript(transcript))
                    }
                case "response.text.delta", "response.audio_transcript.delta":
                    if let delta = json["delta"] as? String {
                        accumulated += delta
                        cb?(.responseTextDelta(delta))
                    }
                case "response.function_call_arguments.done":
                    if let callID = json["call_id"] as? String,
                       let name = json["name"] as? String,
                       let args = json["arguments"] as? String {
                        cb?(.toolCall(id: callID, name: name, argumentsJSON: args))
                    }
                case "response.done":
                    let doneText = accumulated
                    accumulated = ""
                    cb?(.responseCompleted(doneText))
                case "error":
                    let msg = (json["error"] as? [String: Any])?["message"] as? String ?? "Realtime error"
                    cb?(.disconnected(reason: msg))
                default:
                    break
                }
            } catch {
                let (wasConnected, cb) = lock.withLock { () -> (Bool, (@Sendable (LiveRealtimeEvent) -> Void)?) in
                    let prev = self._connected
                    self._connected = false
                    return (prev, self.onEvent)
                }
                if wasConnected {
                    cb?(.disconnected(reason: error.localizedDescription))
                }
                return
            }
        }
    }
}

// MARK: Google Gemini Live WebSocket client (PCM16 audio + opt-in throttled JPEG frames + tool calls)

/// Clean-room client for Google's documented public Gemini Live API
/// (`wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent`).
/// Sends the user's API key via the `x-goog-api-key` header (never in query params/logs).
/// Streams live PCM16 audio and optional throttled JPEG vision frames only behind explicit user opt-ins.
public final class GeminiLiveTransport: LiveRealtimeTransport, @unchecked Sendable {
    public static let maxVisionFrameBytes = 150_000

    private let lock = NSLock()
    private let session: URLSession
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var onEvent: (@Sendable (LiveRealtimeEvent) -> Void)?
    private var _connected = false

    public var isConnected: Bool { lock.withLock { _connected } }

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// Pure payload builders for deterministic offline wire-framing verification.
    public static func buildSetupPayload(
        model: String,
        instructions: String,
        enableFullLiveDriveTools: Bool = false,
        enableNativeAudioOutput: Bool = false
    ) -> [String: Any] {
        let modelPath = model.hasPrefix("models/") ? model : "models/\(model)"
        let modalities = enableNativeAudioOutput ? ["AUDIO"] : ["TEXT"]
        let declarations = enableFullLiveDriveTools
            ? LiveRealtimeToolSpecs.geminiFullLiveFunctionDeclarations
            : LiveRealtimeToolSpecs.geminiFunctionDeclarations
        var setup: [String: Any] = [
            "model": modelPath,
            "generationConfig": [
                "responseModalities": modalities,
            ],
            "systemInstruction": [
                "parts": [["text": instructions]],
            ],
            "tools": [
                ["functionDeclarations": declarations],
            ],
        ]
        if enableNativeAudioOutput {
            setup["outputAudioTranscription"] = [:]
            setup["inputAudioTranscription"] = [:]
        }
        return ["setup": setup]
    }

    public static func buildRealtimeAudioPayload(pcm16Data: Data, sampleRate: Int = 16_000) -> [String: Any] {
        [
            "realtimeInput": [
                "mediaChunks": [
                    [
                        "mimeType": "audio/pcm;rate=\(sampleRate)",
                        "data": pcm16Data.base64EncodedString(),
                    ],
                ],
            ],
        ]
    }

    /// Validates JPEG SOI magic bytes (`0xFF 0xD8 0xFF`) and byte budget before labeling as
    /// `image/jpeg`. Rejects PNG or malformed payloads so bytes are never mislabeled.
    public static func isValidJPEG(_ data: Data) -> Bool {
        data.count >= 3 && data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF
    }

    public static func buildRealtimeVisionPayload(jpegData: Data) -> [String: Any]? {
        guard isValidJPEG(jpegData), jpegData.count <= maxVisionFrameBytes else { return nil }
        return [
            "realtimeInput": [
                "mediaChunks": [
                    [
                        "mimeType": "image/jpeg",
                        "data": jpegData.base64EncodedString(),
                    ],
                ],
            ],
        ]
    }

    public static func buildToolResponsePayload(callID: String, name: String, output: String) -> [String: Any] {
        [
            "toolResponse": [
                "functionResponses": [
                    [
                        "id": callID,
                        "name": name,
                        "response": ["output": output],
                    ],
                ],
            ],
        ]
    }

    public func connect(
        endpointHost: String,
        model: String,
        apiKey: String,
        instructions: String,
        enableAudioInput: Bool,
        enableVisionFrames: Bool,
        onEvent: @escaping @Sendable (LiveRealtimeEvent) -> Void
    ) async throws {
        try await connect(
            endpointHost: endpointHost,
            model: model,
            apiKey: apiKey,
            instructions: instructions,
            enableAudioInput: enableAudioInput,
            enableVisionFrames: enableVisionFrames,
            enableFullLiveDriveTools: false,
            enableNativeAudioOutput: false,
            onEvent: onEvent
        )
    }

    public func connect(
        endpointHost: String,
        model: String,
        apiKey: String,
        instructions: String,
        enableAudioInput: Bool,
        enableVisionFrames: Bool,
        enableFullLiveDriveTools: Bool,
        enableNativeAudioOutput: Bool,
        onEvent: @escaping @Sendable (LiveRealtimeEvent) -> Void
    ) async throws {
        disconnect()
        guard endpointHost.lowercased() == "generativelanguage.googleapis.com", !apiKey.isEmpty else {
            throw URLError(.userAuthenticationRequired)
        }
        var components = URLComponents()
        components.scheme = "wss"
        components.host = endpointHost
        components.path = "/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
        guard let url = components.url else { throw URLError(.badURL) }

        var request = URLRequest(url: url)
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

        let ws = session.webSocketTask(with: request)
        lock.withLock {
            self.webSocketTask = ws
            self.onEvent = onEvent
            self._connected = true
        }
        ws.resume()

        try await sendJSON(
            Self.buildSetupPayload(
                model: model,
                instructions: instructions,
                enableFullLiveDriveTools: enableFullLiveDriveTools,
                enableNativeAudioOutput: enableNativeAudioOutput
            ),
            over: ws
        )
        onEvent(.connected)

        let reader = Task<Void, Never> { [weak self] in
            await self?.readLoop(ws)
        }
        lock.withLock { self.receiveTask = reader }
    }

    public func sendUserText(_ text: String) async throws {
        guard let ws = lock.withLock({ _connected ? webSocketTask : nil }) else {
            throw URLError(.networkConnectionLost)
        }
        let payload: [String: Any] = [
            "clientContent": [
                "turns": [
                    [
                        "role": "user",
                        "parts": [["text": text]],
                    ],
                ],
                "turnComplete": true,
            ],
        ]
        try await sendJSON(payload, over: ws)
    }

    public func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async throws {
        guard !pcmData.isEmpty, let ws = lock.withLock({ _connected ? webSocketTask : nil }) else { return }
        try await sendJSON(Self.buildRealtimeAudioPayload(pcm16Data: pcmData, sampleRate: sampleRate), over: ws)
    }

    public func sendVisionFrameJPEG(_ jpegData: Data) async throws {
        guard let payload = Self.buildRealtimeVisionPayload(jpegData: jpegData),
              let ws = lock.withLock({ _connected ? webSocketTask : nil }) else { return }
        try await sendJSON(payload, over: ws)
    }

    public func sendToolResult(callID: String, name: String, output: String) async throws {
        guard let ws = lock.withLock({ _connected ? webSocketTask : nil }) else { return }
        try await sendJSON(Self.buildToolResponsePayload(callID: callID, name: name, output: output), over: ws)
    }

    public func cancelActiveResponse() async {
        // Gemini Live handles barge-in naturally when new client/audio input arrives; mark local interruption.
        let cb = lock.withLock { onEvent }
        cb?(.interrupted)
    }

    public func disconnect() {
        let (ws, reader) = lock.withLock {
            defer {
                self.webSocketTask = nil
                self.receiveTask = nil
                self.onEvent = nil
                self._connected = false
            }
            return (self.webSocketTask, self.receiveTask)
        }
        reader?.cancel()
        ws?.cancel(with: .normalClosure, reason: nil)
    }

    private func sendJSON(_ object: [String: Any], over ws: URLSessionWebSocketTask) async throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        guard let str = String(data: data, encoding: .utf8) else { throw URLError(.cannotParseResponse) }
        try await ws.send(.string(str))
    }

    private func readLoop(_ ws: URLSessionWebSocketTask) async {
        var accumulated = ""
        while !Task.isCancelled {
            do {
                let message = try await ws.receive()
                let raw: String
                switch message {
                case let .string(s): raw = s
                case let .data(d): raw = String(data: d, encoding: .utf8) ?? ""
                @unknown default: continue
                }
                guard let data = raw.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                let cb = lock.withLock { onEvent }

                if let serverContent = json["serverContent"] as? [String: Any] {
                    if (serverContent["interrupted"] as? Bool) == true {
                        accumulated = ""
                        cb?(.interrupted)
                    }
                    if let inputTx = serverContent["inputTranscription"] as? [String: Any],
                       let text = inputTx["text"] as? String, !text.isEmpty {
                        cb?(.userTranscript(text))
                    }
                    if let outputTx = serverContent["outputTranscription"] as? [String: Any],
                       let text = outputTx["text"] as? String, !text.isEmpty {
                        accumulated += text
                        cb?(.responseTextDelta(text))
                    }
                    if let modelTurn = serverContent["modelTurn"] as? [String: Any],
                       let parts = modelTurn["parts"] as? [[String: Any]] {
                        for part in parts {
                            if let text = part["text"] as? String, !text.isEmpty {
                                accumulated += text
                                cb?(.responseTextDelta(text))
                            }
                            if let inline = part["inlineData"] as? [String: Any],
                               let mime = (inline["mimeType"] as? String)?.lowercased(),
                               mime.hasPrefix("audio/pcm"),
                               let b64 = inline["data"] as? String,
                               let pcm = Data(base64Encoded: b64),
                               !pcm.isEmpty {
                                cb?(.audioOutputPCM24kHz(pcm))
                            }
                        }
                    }
                    if (serverContent["turnComplete"] as? Bool) == true {
                        let done = accumulated
                        accumulated = ""
                        cb?(.responseCompleted(done))
                    }
                }

                if let toolCall = json["toolCall"] as? [String: Any],
                   let calls = toolCall["functionCalls"] as? [[String: Any]] {
                    for call in calls {
                        let id = (call["id"] as? String) ?? UUID().uuidString
                        guard let name = call["name"] as? String else { continue }
                        let argsDict = (call["args"] as? [String: Any]) ?? [:]
                        let argsData = (try? JSONSerialization.data(withJSONObject: argsDict)) ?? Data("{}".utf8)
                        let argsJSON = String(data: argsData, encoding: .utf8) ?? "{}"
                        cb?(.toolCall(id: id, name: name, argumentsJSON: argsJSON))
                    }
                }
            } catch {
                let (wasConnected, cb) = lock.withLock { () -> (Bool, (@Sendable (LiveRealtimeEvent) -> Void)?) in
                    let prev = self._connected
                    self._connected = false
                    return (prev, self.onEvent)
                }
                if wasConnected {
                    cb?(.disconnected(reason: error.localizedDescription))
                }
                return
            }
        }
    }
}

// MARK: Opt-in throttled Live Vision frame streamer (<= 1 fps, never persisted, fail-closed)

/// Ephemeral throttled screen frame streamer for vision-capable Live transports.
/// Enforces <= 1 fps, validated JPEG format (`0xFF 0xD8 0xFF`), <= 150 KB cap, re-validates
/// `canCapture()` and `captureToken()` both before AND after async capture (invalidating in-flight
/// frames on mute, handover, close, or target change), and never persists frames.
@MainActor
public final class LiveVisionStreamer {
    public let minIntervalSeconds: TimeInterval
    private var task: Task<Void, Never>?
    private var lastFrameHash: String?
    public private(set) var framesSentCount: Int = 0

    public init(minIntervalSeconds: TimeInterval = 1.0) {
        self.minIntervalSeconds = max(0.33, minIntervalSeconds)
    }

    /// After a privacy pause the same pixels still need fresh coordinate geometry.
    func forgetLastFrame() { lastFrameHash = nil }

    public func start(
        canCapture: @escaping @MainActor () -> Bool,
        captureToken: @escaping @MainActor () -> String = { "" },
        captureFrame: @escaping @MainActor () async -> (jpegData: Data, frameHash: String)?,
        sendFrame: @escaping @MainActor (Data) async -> Void
    ) {
        stop()
        lastFrameHash = nil
        framesSentCount = 0
        let intervalNs = UInt64(minIntervalSeconds * 1_000_000_000)
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if canCapture() {
                    let startToken = captureToken()
                    if let frame = await captureFrame(),
                       !Task.isCancelled,
                       canCapture(),
                       captureToken() == startToken,
                       GeminiLiveTransport.isValidJPEG(frame.jpegData),
                       frame.jpegData.count <= GeminiLiveTransport.maxVisionFrameBytes,
                       frame.frameHash != self.lastFrameHash {
                        self.lastFrameHash = frame.frameHash
                        await sendFrame(frame.jpegData)
                        self.framesSentCount += 1
                    }
                }
                try? await Task.sleep(nanoseconds: intervalNs)
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
        lastFrameHash = nil
    }
}
