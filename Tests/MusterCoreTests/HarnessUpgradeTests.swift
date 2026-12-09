import Foundation
@testable import MusterCore
import Testing

@Suite("Harness & Code Room Upgrades", .serialized)
struct HarnessUpgradeTests {
    // MARK: - ChatGPT Plan native Muster harness

    @Test func chatGPTPlanEncodesNativeToolsFunctionCallsAndReasoning() throws {
        let tool = ToolSpec(
            name: "read_file",
            description: "Read a file",
            parameters: .object(["type": .string("object"), "properties": .object(["path": .object(["type": .string("string")])])])
        )
        let call = ToolCall(id: "fc_1", name: "read_file", arguments: #"{"path":"Package.swift"}"#)
        let data = try ChatGPTPlan.responsesBody(
            model: "gpt-6.2-sol",
            turns: [
                ChatTurn(role: .system, content: "Be sharp."),
                ChatTurn(role: .user, content: "Inspect Package.swift"),
                ChatTurn(role: .assistant, content: "Checking.", toolCalls: [call]),
                .toolResult(for: call, "1\t// swift-tools-version: 6.0"),
            ],
            tools: [tool],
            effort: .high
        )
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["instructions"] as? String == "Be sharp.")
        #expect((json["reasoning"] as? [String: String])?["effort"] == "high")
        let tools = try #require(json["tools"] as? [[String: Any]])
        #expect(tools.count == 1)
        #expect(tools[0]["type"] as? String == "function")
        #expect(tools[0]["name"] as? String == "read_file")

        let input = try #require(json["input"] as? [[String: Any]])
        #expect(input.count == 4)
        #expect(input[0]["role"] as? String == "user")
        #expect(input[1]["role"] as? String == "assistant")
        #expect(input[1]["content"] as? String == "Checking.")
        #expect(input[2]["type"] as? String == "function_call")
        #expect(input[2]["call_id"] as? String == "fc_1")
        #expect(input[2]["name"] as? String == "read_file")
        #expect(input[3]["type"] as? String == "function_call_output")
        #expect(input[3]["call_id"] as? String == "fc_1")
        #expect(input[3]["output"] as? String == "1\t// swift-tools-version: 6.0")
    }

    @Test func chatGPTEventsParseFunctionCallsReasoningAndUsage() {
        #expect(
            ChatGPTEvents.parse(#"data: {"type":"response.reasoning_summary_text.delta","delta":"Plan"}"#)
                == .thinking("Plan")
        )
        #expect(
            ChatGPTEvents.parse(#"data: {"type":"response.output_item.added","output_index":0,"item":{"id":"item_1","type":"function_call","call_id":"call_1","name":"find_files"}}"#)
                == .functionCallStart(outputIndex: 0, itemID: "item_1", callID: "call_1", name: "find_files")
        )
        #expect(
            ChatGPTEvents.parse(#"data: {"type":"response.function_call_arguments.delta","output_index":0,"item_id":"item_1","delta":"{\"pattern\":\"*.swift\"}"}"#)
                == .functionCallArgumentsDelta(outputIndex: 0, itemID: "item_1", delta: #"{"pattern":"*.swift"}"#)
        )
        #expect(
            ChatGPTEvents.parse(#"data: {"type":"response.output_item.done","output_index":0,"item":{"id":"item_1","type":"function_call","call_id":"call_1","name":"find_files","arguments":"{\"pattern\":\"*.swift\"}"}}"#)
                == .functionCallDone(outputIndex: 0, itemID: "item_1", callID: "call_1", name: "find_files", arguments: #"{"pattern":"*.swift"}"#)
        )
        let completedLine = #"data: {"type":"response.completed","response":{"usage":{"input_tokens":1200,"output_tokens":340,"input_tokens_details":{"cached_tokens":900},"output_tokens_details":{"reasoning_tokens":120}}}}"#
        #expect(ChatGPTEvents.parse(completedLine) == .completed)
        let usage = ChatGPTEvents.usage(from: completedLine)
        #expect(usage == TokenUsage(input: 1200, output: 340, cached: 900, reasoning: 120))
    }

    @Test func chatGPTPlanProviderStreamsToolCallsAndCachesModelsAcrossSteps() async throws {
        ChatGPTStubProtocol.respond([
            (200, #"{"models":[{"slug":"gpt-6.2-sol","visibility":"list"}]}"#),
            (200, """
            data: {"type":"response.output_item.added","output_index":0,"item":{"id":"item_1","type":"function_call","call_id":"call_7","name":"read_file"}}

            data: {"type":"response.function_call_arguments.delta","output_index":0,"item_id":"item_1","delta":"{\\"path\\":\\"a.swift\\"}"}

            data: {"type":"response.output_item.done","output_index":0,"item":{"id":"item_1","type":"function_call","call_id":"call_7","name":"read_file","arguments":"{\\"path\\":\\"a.swift\\"}"}}

            data: {"type":"response.completed","response":{"usage":{"input_tokens":100,"output_tokens":20}}}

            """),
            // Second turn reuses the cached model list — no extra /v1/models request.
            (200, """
            data: {"type":"response.output_text.delta","delta":"All good."}

            data: {"type":"response.completed"}

            """),
        ])
        let provider = ChatGPTPlanProvider(
            accessToken: { "token" },
            session: ChatGPTStubProtocol.session(),
            endpoint: URL(string: "https://example.test/v1/responses")!,
            modelsEndpoint: URL(string: "https://example.test/v1/models")!
        )
        let tool = ToolSpec(name: "read_file", description: "Read", parameters: .object(["type": .string("object")]))

        var firstEvents: [StreamEvent] = []
        for try await event in provider.stream(model: ChatGPTPlan.latestModel, turns: [ChatTurn(role: .user, content: "hi")], tools: [tool]) {
            firstEvents.append(event)
        }
        #expect(firstEvents.contains(.toolCall(ToolCall(id: "call_7", name: "read_file", arguments: #"{"path":"a.swift"}"#))))
        #expect(firstEvents.contains(.usage(TokenUsage(input: 100, output: 20, cached: 0, reasoning: 0))))

        var secondEvents: [StreamEvent] = []
        for try await event in provider.stream(model: ChatGPTPlan.latestModel, turns: [ChatTurn(role: .user, content: "next")], tools: [tool]) {
            secondEvents.append(event)
        }
        #expect(secondEvents == [.text("All good.")])
    }

    @MainActor
    @Test func chatGPTPlanTeammateUsesMusterHarnessAndReasoningEffort() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = StateStore(fileURL: dir.appendingPathComponent("state.json"))
        var state = AppState.initial()
        state.agents[0].providerID = ChatGPTPlan.providerID
        state.agents[0].model = ChatGPTPlan.latestModel
        try store.save(state)
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        let agent = try #require(model.agents.first)

        #expect(model.offersTools(to: agent))
        #expect(model.toolAccess(for: agent) == .muster)
        #expect(ChatGPTPlan.preset().takesReasoningEffort)
    }

    // MARK: - Workspace find_files, ripgrep search_files, smart edit_file

    @Test func workspaceFindMatchesGlobsAndSkipsGeneratedFolders() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let space = Workspace(root: dir)
        try space.write("Sources/App/Main.swift", "print(1)\n")
        try space.write("Sources/UI/RoomView.swift", "struct RoomView {}\n")
        try space.write("README.md", "# Docs\n")
        try space.write(".build/debug/Noise.swift", "ignored\n")
        try space.write("node_modules/pkg/index.swift", "ignored\n")

        let swiftFiles = try space.find("*.swift")
        #expect(swiftFiles.contains("Sources/App/Main.swift"))
        #expect(swiftFiles.contains("Sources/UI/RoomView.swift"))
        #expect(!swiftFiles.contains("README.md"))
        #expect(!swiftFiles.contains("Noise.swift"))
        #expect(!swiftFiles.contains("node_modules"))

        let uiOnly = try space.find("Sources/UI/*.swift")
        #expect(uiOnly == "Sources/UI/RoomView.swift")
    }

    @Test func workspaceSearchSupportsGlobFilesOnlyAndContext() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let space = Workspace(root: dir)
        try space.write("Sources/Alpha.swift", "line 1\nlet target = 42\nline 3\n")
        try space.write("Docs/Notes.md", "target in markdown\n")

        let swiftOnly = try space.search("target", glob: "*.swift")
        #expect(swiftOnly.contains("Sources/Alpha.swift:2:"))
        #expect(!swiftOnly.contains("Docs/Notes.md"))

        let filesOnly = try space.search("target", filesOnly: true)
        #expect(filesOnly.contains("Sources/Alpha.swift"))
        #expect(filesOnly.contains("Docs/Notes.md"))
        #expect(!filesOnly.contains("let target = 42"))

        let withContext = try space.search("target", glob: "*.swift", context: 1)
        #expect(withContext.contains("line 1"))
        #expect(withContext.contains("line 3"))
    }

    @Test func workspaceEditProvidesClosestLineHintAndAtomicMultiEdit() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let space = Workspace(root: dir)
        try space.write("Sample.swift", "let first = 1\nlet second = 2\nlet third = 3\n")

        // Atomic multi-edit applies both edits in one pass.
        let result = try space.editMultiple("Sample.swift", edits: [
            .init(old_text: "let first = 1", new_text: "let first = 10"),
            .init(old_text: "let third = 3", new_text: "let third = 30"),
        ])
        #expect(result.places == 2)
        #expect(try space.read("Sample.swift") == "let first = 10\nlet second = 2\nlet third = 30\n")

        // If a later edit fails, disk content stays untouched and error shows nearby lines.
        do {
            _ = try space.editMultiple("Sample.swift", edits: [
                .init(old_text: "let first = 10", new_text: "let first = 999"),
                .init(old_text: "    let second = 2\n    WRONG LINE", new_text: "nope"),
            ])
            Issue.record("Expected editMultiple to throw")
        } catch let WorkspaceError.noMatchWithHint(path, hint) {
            #expect(path == "Sample.swift")
            #expect(hint.contains("let second = 2"))
        }
        #expect(try space.read("Sample.swift") == "let first = 10\nlet second = 2\nlet third = 30\n")
    }

    // MARK: - PR-grade read_git

    @Test func gitRefValidationRejectsFlagsAndAllowsRanges() async throws {
        #expect(Git.isSafeRef("main...HEAD"))
        #expect(Git.isSafeRef("HEAD~3..HEAD"))
        #expect(Git.isSafeRef("origin/main"))
        #expect(!Git.isSafeRef("--exec=evil"))
        #expect(!Git.isSafeRef("-u"))
        #expect(!Git.isSafeRef("main HEAD"))
        #expect(!Git.isSafeRef(""))

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = await CommandRunner.execute(["/usr/bin/git", "init", "-b", "main"], in: dir, timeout: 10, sandboxed: false)
        _ = await CommandRunner.execute(["/usr/bin/git", "config", "user.email", "test@example.com"], in: dir, timeout: 10, sandboxed: false)
        _ = await CommandRunner.execute(["/usr/bin/git", "config", "user.name", "Test"], in: dir, timeout: 10, sandboxed: false)
        try "v1\n".write(to: dir.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        _ = await CommandRunner.execute(["/usr/bin/git", "add", "file.txt"], in: dir, timeout: 10, sandboxed: false)
        _ = await CommandRunner.execute(["/usr/bin/git", "commit", "-m", "initial"], in: dir, timeout: 10, sandboxed: false)
        try "v2\n".write(to: dir.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        _ = await CommandRunner.execute(["/usr/bin/git", "commit", "-am", "second"], in: dir, timeout: 10, sandboxed: false)

        let rejected = await Git.read(.diff, ref: "--output=/tmp/x", in: dir)
        #expect(rejected.hasPrefix("Error: invalid git ref"))

        let rangeDiff = await Git.read(.diff, ref: "HEAD~1..HEAD", in: dir)
        #expect(rangeDiff.contains("+v2"))

        let shown = await Git.read(.show, ref: "HEAD", in: dir)
        #expect(shown.contains("second"))
        #expect(shown.contains("+v2"))

        let branches = await Git.read(.branches, in: dir)
        #expect(branches.contains("main"))
    }

    // MARK: - Code-aware Project Rooms

    @MainActor
    @Test func codeRoomLetsMultipleModelsInspectFilesDirectlyAndHandOffByMention() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let repo = dir.appendingPathComponent("repo")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try "let retryLimit = 3\n".write(to: repo.appendingPathComponent("Retry.swift"), atomically: true, encoding: .utf8)

        let store = StateStore(fileURL: dir.appendingPathComponent("state.json"))
        try store.save(AppState.demo())
        let lead = ScriptedProvider([
            [call("find_files", #"{"pattern":"*.swift"}"#), call("read_file", #"{"path":"Retry.swift"}"#, id: "call_2")],
            [.text("Retry.swift line 1 sets retryLimit = 3. @Fleet thoughts?")],
        ])
        let fleet = ScriptedProvider([
            [call("search_files", #"{"pattern":"retryLimit"}"#)],
            [.text("Confirmed in Retry.swift:1 — bump it to 5 with backoff.")],
        ])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { config, _ in
            switch config.name {
            case "Anthropic": lead
            case "OpenAI": fleet
            default: ScriptedProvider(text: "ok")
            }
        }
        let ids = Dictionary(uniqueKeysWithValues: model.agents.map { ($0.name, $0.id) })
        let room = model.addRoom(name: "PR Review", memberIDs: [ids["Lead"]!, ids["Fleet"]!], project: repo.path)

        model.post("review Retry.swift", to: room.id)
        await model.waitForRoom(room.id)

        let offeredToLead = try #require(lead.received.first?.tools.map(\.name))
        #expect(offeredToLead.contains("find_files"))
        #expect(offeredToLead.contains("read_file"))
        #expect(offeredToLead.contains("search_files"))
        // Write/command tools stay out of rooms.
        #expect(!offeredToLead.contains("edit_file"))
        #expect(!offeredToLead.contains("run_command"))

        let messages = try #require(model.room(room.id)?.messages)
        #expect(messages.count == 3)
        #expect(messages[1].content.contains("retryLimit = 3"))
        #expect(messages[2].content.contains("Retry.swift:1"))
        #expect(model.roomActivity[room.id] == nil)
    }
}

/// Dedicated URLProtocol for `HarnessUpgradeTests` so parallel suites never share `StubProtocol`'s queue.
private final class ChatGPTStubProtocol: URLProtocol {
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
