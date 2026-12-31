import Foundation
import MusterCore
import Testing
#if os(macOS)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif

@Suite("Local brains")
struct LocalBrainTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    /// A stand-in for the real tool: a script named like it that prints `output` and exits.
    func fake(_ brain: LocalBrain, printing output: String, stderr: String = "", status: Int32 = 0) throws -> LocalBrainLocator {
        let bin = directory.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = bin.appendingPathComponent(brain.command)
        let body = """
        #!/bin/sh
        cat > /dev/null
        cat <<'OUT'
        \(output)
        OUT
        printf '%s' '\(stderr)' >&2
        exit \(status)
        """
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return LocalBrainLocator(folders: [bin])
    }

    func reply(_ brain: LocalBrain, _ locator: LocalBrainLocator) async throws -> String {
        let provider = LocalBrainProvider(brain: brain, locator: locator, directory: directory.appendingPathComponent("run"))
        var text = ""
        let model = brain == .openCode ? "test/provider-model" : brain.defaultModel
        for try await event in provider.stream(model: model, turns: [ChatTurn(role: .user, content: "hi")]) {
            if case let .text(piece) = event { text += piece }
        }
        return text
    }

    @Test func claudeCodeStreamsItsWordsAndIgnoresTheRest() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let locator = try fake(.claudeCode, printing: """
        {"type":"system","subtype":"init","tools":[]}
        {"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"hello "}}}
        {"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"there"}}}
        {"type":"result","subtype":"success","is_error":false,"result":"hello there"}
        """)
        #expect(try await reply(.claudeCode, locator) == "hello there")
    }

    @Test func planUsageIsReadFromClaudeCode() {
        let line = #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","resetsAt":1793733000,"unifiedWindows":{"five_hour":{"utilization":0.56}}}}"#
        #expect(LocalBrain.claudeCode.parse(line) == .usage(used: 0.56, resetsAt: Date(timeIntervalSince1970: 1_793_733_000), weekly: nil, weeklyResetsAt: nil))
    }


    @Test func theWeekIsReadBesideTheFiveHours() {
        let line = #"{"type":"rate_limit_event","rate_limit_info":{"resetsAt":1793733000,"unifiedWindows":{"five_hour":{"utilization":0.66},"seven_day":{"utilization":0.79,"resetsAt":1794000000}}}}"#
        guard case let .usage(used, resets, weekly, weeklyResets) = LocalBrain.claudeCode.parse(line) else {
            Issue.record("expected a usage event")
            return
        }
        #expect(used == 0.66)
        #expect(resets == Date(timeIntervalSince1970: 1_793_733_000))
        #expect(weekly == 0.79)
        #expect(weeklyResets == Date(timeIntervalSince1970: 1_794_000_000))
    }
    @Test func theFinalResultStandsInWhenNoWordsStreamed() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let locator = try fake(.claudeCode, printing: #"{"type":"result","is_error":false,"result":"just this"}"#)
        #expect(try await reply(.claudeCode, locator) == "just this")
    }

    @Test func anErrorResultBecomesTheTeammatesError() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let locator = try fake(.claudeCode, printing: #"{"type":"result","is_error":true,"result":"Not logged in"}"#, status: 1)
        await #expect(throws: LocalBrainError.failed("Not logged in")) { try await reply(.claudeCode, locator) }
    }

    @Test func openCodeTextPartsAreTheReply() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let locator = try fake(.openCode, printing: """
        {"type":"step_start","part":{"type":"step-start"}}
        {"type":"text","part":{"type":"text","text":"hello there"}}
        {"type":"step_finish","part":{"type":"step-finish","reason":"stop"}}
        """)
        #expect(try await reply(.openCode, locator) == "hello there")
    }

    @Test func aRefusalOnlyInOpenCodesLogStillEndsTheAnswer() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = #"timestamp=x level=ERROR message="stream error" error.error="AI_APICallError: Free usage limit reached. Subscribe to keep going.""#
        let locator = try fake(.openCode, printing: "", stderr: log)
        await #expect(throws: LocalBrainError.failed("OpenCode: Free usage limit reached. Subscribe to keep going.")) {
            try await reply(.openCode, locator)
        }
    }

    @Test func aMissingToolSaysHowToFixIt() async throws {
        let provider = LocalBrainProvider(brain: .openCode, locator: LocalBrainLocator(folders: [directory]), directory: directory)
        await #expect(throws: LocalBrainError.notInstalled("OpenCode")) {
            for try await _ in provider.stream(model: "", turns: [ChatTurn(role: .user, content: "hi")]) {}
        }
    }

    @Test func claudeCodeRunsWithNothingOfItsOwn() {
        let arguments = LocalBrain.claudeCode.arguments(model: "sonnet", system: "Be brief.", prompt: "hi")
        for flag in ["--tools", "--strict-mcp-config", "--no-session-persistence", "--disable-slash-commands"] {
            #expect(arguments.contains(flag))
        }
        #expect(arguments[arguments.firstIndex(of: "--tools")! + 1] == "")
        #expect(arguments.suffix(2) == ["--system-prompt", "Be brief."])
        #expect(!arguments.contains("hi"))
    }

    @Test func openCodeKeepsOnlyReadForTheFreeTier() throws {
        let raw = try #require(LocalBrain.openCode.environment["OPENCODE_CONFIG_CONTENT"])
        let parsed = try JSONSerialization.jsonObject(with: Data(raw.utf8))
        let object = try #require(parsed as? [String: Any])
        let tools = try #require(object["tools"] as? [String: Any])
        // Off by the wildcard: OpenCode allows any tool it is not told about.
        #expect(tools["*"] as? Bool == false)
        #expect(tools["read"] as? Bool == true)
        #expect(tools.filter { ($0.value as? Bool) == true }.keys.sorted() == ["read"])
        // Its last matching rule wins, so `read` has to come after the wildcard.
        let wildcard = try #require(raw.range(of: #""*""#)), read = try #require(raw.range(of: #""read""#))
        #expect(wildcard.lowerBound < read.lowerBound)
        let permission = try #require(object["permission"] as? [String: Any])
        #expect(permission["external_directory"] as? String == "deny")
    }

    @Test func openCodeUsesOnlyCurrentFreeModelsAndCanReplaceADeprecatedOne() {
        let catalog = """
        opencode/old-free
        {"providerID":"opencode","status":"deprecated","release_date":"2026-11-12","cost":{"input":0,"output":0,"cache":{"read":0,"write":0}},"capabilities":{"toolcall":true}}
        opencode/deepseek-v4.1-flash-free
        {"providerID":"opencode","status":"active","release_date":"2026-11-17","cost":{"input":0,"output":0,"cache":{"read":0,"write":0}},"capabilities":{"toolcall":true}}
        opencode/paid
        {"providerID":"opencode","status":"active","release_date":"2026-11-18","cost":{"input":1,"output":1,"cache":{"read":0,"write":0}},"capabilities":{"toolcall":true}}
        other/free
        {"providerID":"other","status":"active","release_date":"2026-11-19","cost":{"input":0,"output":0,"cache":{"read":0,"write":0}},"capabilities":{"toolcall":true}}
        opencode/no-tools-free
        {"providerID":"opencode","status":"active","release_date":"2026-11-19","cost":{"input":0,"output":0,"cache":{"read":0,"write":0}},"capabilities":{"toolcall":false}}
        """
        let choices = LocalBrain.currentFreeOpenCodeModels(in: catalog)

        #expect(choices == ["opencode/deepseek-v4.1-flash-free"])
        #expect(LocalBrain.resolvedOpenCodeFreeModel(selected: LocalBrain.openCodeAutoFreeModel, available: choices) == choices.first)
        #expect(LocalBrain.resolvedOpenCodeFreeModel(selected: "opencode/old-free", available: choices) == choices.first)
        #expect(LocalBrain.deprecatedOpenCodeFreeReplacement(
            in: "OpenCode: Model glm-5.3-flash-free has been deprecated. Use deepseek-v4.1-flash-free instead."
        ) == "opencode/deepseek-v4.1-flash-free")
        #expect(LocalBrain.deprecatedOpenCodeFreeModels(
            in: "OpenCode: Model glm-5.3-flash-free has been deprecated. Use deepseek-v4.1-flash-free instead."
        )?.expired == "opencode/glm-5.3-flash-free")
    }

    @Test func openCodeListsItsFreeCatalogDynamically() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let catalog = """
        opencode/deepseek-v4.1-flash-free
        {"providerID":"opencode","status":"active","release_date":"2026-11-17","cost":{"input":0,"output":0,"cache":{"read":0,"write":0}},"capabilities":{"toolcall":true}}
        opencode/paid-model
        {"providerID":"opencode","status":"active","release_date":"2026-11-18","cost":{"input":1,"output":1,"cache":{"read":0,"write":0}},"capabilities":{"toolcall":true}}
        """
        let locator = try fake(.openCode, printing: catalog)
        let provider = LocalBrainProvider(brain: .openCode, locator: locator, directory: directory.appendingPathComponent("run"))

        #expect(try await provider.models() == ["opencode/deepseek-v4.1-flash-free"])
    }

    @Test func aFullAccessClaudeCodeRunsInTheProjectWithItsOwnTools() {
        let own = LocalBrain.claudeCode.arguments(model: "opus", system: "Be brief.", prompt: "hi", access: .ownTools)
        #expect(!own.contains("--tools"))
        #expect(own.contains("--dangerously-skip-permissions"))
        #expect(own.contains("--append-system-prompt"))
        #expect(!own.contains("--system-prompt"))
        #expect(own.contains("Be brief."))
        // The same brain chatting only still gets every tool off.
        let chat = LocalBrain.claudeCode.arguments(model: "opus", system: "Be brief.", prompt: "hi")
        #expect(chat.contains("--tools"))
        #expect(chat.contains("--system-prompt"))
    }

    @Test func claudeCodeUsesExactVersionedModelsAndUpgradesBareAliases() throws {
        #expect(LocalBrain.claudeCode.defaultModel == "claude-sonnet-5-6")
        #expect(LocalBrain.claudeCode.suggestedModels.contains("claude-opus-5-6"))
        #expect(LocalBrain.claudeCode.suggestedModels.contains("claude-sonnet-5-6"))
        #expect(LocalBrain.claudeCode.suggestedModels.contains("claude-opus-5-5"))
        #expect(LocalBrain.claudeCode.suggestedModels.contains("claude-fable-5-2"))
        #expect(LocalBrain.claudeCode.suggestedModels.contains("claude-fable-5-1"))
        #expect(LocalBrain.claudeCode.suggestedModels.contains("claude-fable-5"))
        #expect(!LocalBrain.claudeCode.suggestedModels.contains("opus"))
        #expect(!LocalBrain.claudeCode.suggestedModels.contains("fable"))

        #expect(ModelName.display("claude-fable-5-2") == "Fable 5.2")
        #expect(ModelName.display("claude-fable-5-1") == "Fable 5.1")
        #expect(ModelName.display("claude-fable-5") == "Fable 5")
        #expect(ModelName.display("claude-opus-5-5") == "Opus 5.5")
        #expect(ModelName.display("claude-sonnet-5-5") == "Sonnet 5.5")
        #expect(ModelName.display("claude-haiku-5-5") == "Haiku 5.5")
        #expect(ModelName.display("claude-haiku-4-5-20251001") == "Haiku 4.5")
        #expect(ModelName.display("gpt-6-sol") == "GPT-6 Sol")
        #expect(ModelName.display("gpt-6.2-astra") == "GPT-6.2 Astra")
        #expect(ModelName.display("gpt-reserve") == "GPT Reserve")

        #expect(LocalBrain.resolveClaudeCodeExactModel("opus") == "claude-opus-5-6")
        #expect(LocalBrain.resolveClaudeCodeExactModel("fable") == "claude-fable-5-2")
        #expect(LocalBrain.resolveClaudeCodeExactModel("sonnet") == "claude-sonnet-5-6")
        #expect(LocalBrain.resolveClaudeCodeExactModel("claude-fable-5-1") == "claude-fable-5-1")
        #expect(LocalBrain.resolveClaudeCodeExactModel("claude-opus-4-8") == "claude-opus-4-8")

        // Reads exact enabled models from the freshest ~/.claude/cache/model-catalog/*.json file.
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let catalogDir = home.appendingPathComponent(".claude/cache/model-catalog", isDirectory: true)
        try FileManager.default.createDirectory(at: catalogDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let older = """
        {"version":2,"fetchedAt":1000,"catalog":{"config":{"models":[{"id":"claude-opus-5","name":"Opus 5"}]}}}
        """
        let newer = """
        {"version":2,"fetchedAt":2000,"catalog":{"config":{"models":[
            {"id":"claude-opus-5-5","name":"Opus 5.5"},
            {"id":"claude-fable-5-2","name":"Fable 5.2"},
            {"id":"claude-fable-5-1","name":"Fable 5.1"},
            {"id":"claude-locked-9","name":"Locked","disabled":true}
        ]}}}
        """
        let failed = #"{"failedAt":3000,"failures":1}"#
        try Data(older.utf8).write(to: catalogDir.appendingPathComponent("old.json"))
        try Data(newer.utf8).write(to: catalogDir.appendingPathComponent("new.json"))
        try Data(failed.utf8).write(to: catalogDir.appendingPathComponent("failed.json"))

        #expect(LocalBrain.claudeCodeModels(home: home) == [
            "claude-opus-5-5", "claude-fable-5-2", "claude-fable-5-1",
        ])
    }

    @Test func openCodeDefaultsToItsAutoFreeSelection() {
        #expect(LocalBrain.openCode.defaultModel == LocalBrain.openCodeAutoFreeModel)
        #expect(LocalBrain.openCode.suggestedModels == [LocalBrain.openCodeAutoFreeModel])
        #expect(ModelName.display(LocalBrain.openCodeAutoFreeModel) == "Latest free · OpenCode")
    }

    @Test func earlierTurnsBecomeATranscriptBeforeTheLatestMessage() {
        let (system, prompt) = LocalBrain.prompt(from: [
            ChatTurn(role: .system, content: "You are Fleet."),
            ChatTurn(role: .user, content: "how many vans?"),
            ChatTurn(role: .assistant, content: "Three."),
            ChatTurn(role: .user, content: "and drivers?"),
        ])
        #expect(system == "You are Fleet.")
        #expect(prompt.contains("Them: how many vans?\n\nYou: Three."))
        #expect(prompt.hasSuffix("Answer this, the latest message:\n\nand drivers?"))
        #expect(LocalBrain.prompt(from: [ChatTurn(role: .user, content: "hi")]).prompt == "hi")
    }

    @Test func versionsAreReadAndCompared() {
        #expect(LocalBrainLocator.isNewer("2.1.317", than: "2.1.309"))
        #expect(!LocalBrainLocator.isNewer("2.1.309", than: "2.1.309"))
        #expect(!LocalBrainLocator.isNewer("1.9.0", than: "1.18.33"))
        #expect(ModelName.display("sonnet") == "Sonnet")
        #expect(ModelName.display("opencode/big-pickle") == "Big Pickle")
    }

    @Test func savedStatesGainTheLocalBrains() {
        var state = AppState.initial()
        state.providers.removeAll { LocalBrain(providerID: $0.id) != nil }
        let names = state.migrated().providers.map(\.name)
        #if MUSTER_PERSONAL_CLI_BRAINS
        #expect(names.contains("Claude Code") && names.contains("OpenCode") && names.contains("Codex")
            && names.contains("Gemini plan"))
        #else
        #expect(names.contains("OpenCode"))
        #expect(!names.contains("Claude Code") && !names.contains("Codex") && !names.contains("Gemini plan"))
        #endif
    }

    /// Runs the person's real Claude Code once. Only with MUSTER_LIVE_CLAUDE=1.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MUSTER_LIVE_CLAUDE"] == "1"))
    func liveClaudeCodeAnswers() async throws {
        let provider = LocalBrainProvider(brain: .claudeCode, directory: directory)
        var text = ""
        let turns = [ChatTurn(role: .system, content: "Answer in two words."), ChatTurn(role: .user, content: "Say hello there")]
        var usage: Double?
        for try await event in provider.stream(model: "haiku", turns: turns) {
            if case let .text(piece) = event { text += piece }
            if case let .planUsage(used, _, _, _) = event { usage = used }
        }
        #expect(text.lowercased().contains("hello"))
        print("LIVE plan usage: \(usage.map { "\(Int($0 * 100))%" } ?? "not reported")")
    }

    /// Shows the person's real Claude Code a red picture. Only with MUSTER_LIVE_CLAUDE=1.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MUSTER_LIVE_CLAUDE"] == "1"))
    func liveClaudeCodeSeesAPicture() async throws {
        let width = 64, height = 64
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let file = directory.appendingPathComponent("red.png")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)

        var turn = ChatTurn(role: .user, content: "What single colour fills this picture? One word.")
        turn.images = [try #require(PictureData.prepare(file))]
        let provider = LocalBrainProvider(brain: .claudeCode, directory: directory)
        var text = ""
        for try await event in provider.stream(model: "haiku", turns: [turn]) {
            if case let .text(piece) = event { text += piece }
        }
        #expect(text.lowercased().contains("red"))
    }
}

@Suite("Brain update notices")
struct BrainUpdateTests {
    @Test func onlyNewerVersionsNotDismissedAreShown() {
        let installed: [LocalBrain: String] = [.openCode: "1.19.5"]
        let latest: [LocalBrain: String] = [.openCode: "1.20.0"]
        #expect(BrainUpdate.pending(installed: installed, latest: latest, dismissed: [:])
            == [BrainUpdate(brain: .openCode, installed: "1.19.5", latest: "1.20.0")])
        // Dismissing a version hides that version only; the next one shows again.
        #expect(BrainUpdate.pending(installed: installed, latest: latest, dismissed: ["openCode": "1.20.0"]).isEmpty)
        let newer: [LocalBrain: String] = [.openCode: "1.20.3"]
        #expect(BrainUpdate.pending(installed: installed, latest: newer, dismissed: ["openCode": "1.20.0"]).map(\.latest) == ["1.20.3"])
    }

    @Test func aBrainThatIsNotInstalledHasNoNotice() {
        #expect(BrainUpdate.pending(installed: [:], latest: [.openCode: "2.2.5"], dismissed: [:]).isEmpty)
    }
}

/// Codex as a brain: its own tools off, its events read (ADR 0044).
@Suite("Codex brain")
struct CodexBrainTests {
    @Test func itRunsReadOnlyWithItsOwnToolsOff() {
        let arguments = LocalBrain.codex.arguments(model: "", system: "Be brief.", prompt: "Hi")
        #expect(Array(arguments.prefix(2)) == ["exec", "--json"])
        #expect(arguments.contains("--ephemeral") && arguments.contains("--ignore-user-config"))
        #expect(arguments.contains("read-only"))
        for feature in ["shell_tool", "apps", "plugins", "computer_use", "browser_use"] {
            #expect(arguments.contains(feature), "\(feature) stays off")
        }
        // No model named: the plan's own default.
        #expect(!arguments.contains("-m"))
        #expect(arguments.last?.hasSuffix("Hi") == true)
        #expect(arguments.last?.contains("Be brief.") == true)
        #expect(LocalBrain.codex.arguments(model: "gpt-x", system: nil, prompt: "Hi").contains("gpt-x"))
    }

    @Test func itsAnswerReasoningAndFailuresAreRead() {
        let brain = LocalBrain.codex
        #expect(brain.parse(#"{"type":"item.completed","item":{"id":"item_3","type":"agent_message","text":"Hello there"}}"#) == .text("Hello there"))
        #expect(brain.parse(#"{"type":"item.completed","item":{"id":"item_2","type":"reasoning","text":"Short."}}"#) == .thinking("Short."))
        // Its own warnings are not the answer.
        #expect(brain.parse(#"{"type":"item.completed","item":{"id":"item_0","type":"error","message":"Under-development features enabled"}}"#) == .ignore)
        let failed = #"{"type":"turn.failed","error":{"message":"{\"type\":\"error\",\"status\":400,\"error\":{\"type\":\"invalid_request_error\",\"message\":\"The 'gpt-x' model is not supported when using Codex with a ChatGPT account.\",\"code\":\"model_not_found\"}}"}}"#
        #expect(brain.parse(failed) == .failure("Codex: The 'gpt-x' model is not supported when using Codex with a ChatGPT account."))
        let preset = LocalBrain.codex.preset()
        #expect(preset.name == "Codex" && preset.brand == "openai")
        #if MUSTER_PERSONAL_CLI_BRAINS
        #expect(ProviderConfig.presets().contains { $0.name == "Codex" && $0.brand == "openai" })
        #else
        #expect(!ProviderConfig.presets().contains { $0.name == "Codex" })
        #endif
    }
}

/// Gemini plan through Google's Antigravity CLI: the subscription signs in there, and Muster
/// starts headless turns with every tool denied (ADR 0070).
@Suite("Gemini plan brain")
struct GeminiPlanBrainTests {
    private func fake(_ brain: LocalBrain, printing output: String) throws -> LocalBrainLocator {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bin = directory.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = bin.appendingPathComponent(brain.command)
        try """
        #!/bin/sh
        cat > /dev/null
        cat <<'OUT'
        \(output)
        OUT
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return LocalBrainLocator(folders: [bin])
    }

    private func reply(_ brain: LocalBrain, _ locator: LocalBrainLocator) async throws -> String {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = LocalBrainProvider(brain: brain, locator: locator, directory: directory)
        var text = ""
        for try await event in provider.stream(model: "", turns: [ChatTurn(role: .user, content: "hi")]) {
            if case let .text(piece) = event { text += piece }
        }
        return text
    }

    @Test func chatTurnsDenyEveryToolAndCarryTheInstructionsAndModel() throws {
        let arguments = LocalBrain.gemini.arguments(
            model: "gemini-4-neon-high", system: "Be brief.", prompt: "Hi."
        )
        #expect(Array(arguments.prefix(2)) == ["--output-format", "stream-json"])
        #expect(arguments.contains("--disable-slash-commands"))
        #expect(!arguments.contains("--dangerously-skip-permissions"))

        let settingsIndex = try #require(arguments.firstIndex(of: "--settings"))
        let settingsData = Data(arguments[settingsIndex + 1].utf8)
        let settings = try #require(JSONSerialization.jsonObject(with: settingsData) as? [String: Any])
        let permissions = try #require(settings["permissions"] as? [String: Any])
        let deny = try #require(permissions["deny"] as? [String])
        #expect(Set(deny) == [
            "read_file(*)", "write_file(*)", "read_url(*)", "execute_url(*)", "command(*)", "mcp(*)",
        ])

        let modelIndex = try #require(arguments.firstIndex(of: "--model"))
        #expect(arguments[modelIndex + 1] == "gemini-4-neon-high")
        #expect(arguments.suffix(2).first == "-p")
        #expect(arguments.last?.contains("Be brief.") == true)
        #expect(arguments.last?.hasSuffix("Hi.") == true)
    }

    @Test func anEmptyModelLetsAntigravityChooseAndADashPromptIsNotAFlag() {
        let arguments = LocalBrain.gemini.arguments(model: "", system: nil, prompt: "-please answer")
        #expect(!arguments.contains("--model"))
        #expect(arguments.last?.hasPrefix("\n-please answer") == true)
    }

    @Test func aFullAccessProjectTurnUsesItsOwnToolsWithoutApprovalStalls() {
        let arguments = LocalBrain.gemini.arguments(
            model: "", system: nil, prompt: "Fix it.", access: .ownTools
        )
        #expect(arguments.contains("--dangerously-skip-permissions"))
        #expect(!arguments.contains("--settings"))
        #expect(LocalBrain.gemini.requiresFullAccess == false)
    }

    @Test func itReadsStreamedWordsAndTheTerminalResult() {
        let active = #"{"event":"step_update","step_update":{"step_type":"agent_response","state":"ACTIVE","text_delta":"Hello "}}"#
        let done = #"{"event":"step_update","step_update":{"step_type":"agent_response","state":"DONE","text_delta":"there"}}"#
        let initEvent = #"{"event":"init","conversation_id":"c","init":{"cwd":"/tmp"}}"#
        let success = #"{"event":"result","result":{"status":"SUCCESS","response":"Hello there"}}"#
        let failure = #"{"event":"result","result":{"status":"ERROR","response":"","error":"Authentication required"}}"#

        #expect(LocalBrain.gemini.parse(initEvent) == .ignore)
        #expect(LocalBrain.gemini.parse(active) == .text("Hello "))
        #expect(LocalBrain.gemini.parse(done) == .text("there"))
        #expect(LocalBrain.gemini.parse(success) == .final("Hello there"))
        #expect(LocalBrain.gemini.parse(failure) == .failure(
            "Gemini plan: sign in to Antigravity CLI in Terminal with your Google account, then try again."
        ))
    }

    @Test func toolStepsBecomeActivityInAProjectTurn() {
        let line = #"{"event":"step_update","step_update":{"step_type":"tool","state":"DONE","tool_name":"run_command","tool_info":{"parameters":{"CommandLine":"swift test"}}}}"#
        #expect(LocalBrain.gemini.parse(line) == .tool(name: "run_command", detail: "swift test"))
    }

    @Test func itReadsTheSignedInCatalogFromAgysOutput() {
        let catalog = """
        Fetching available models...
        gemini-4-neon-high           Gemini Neon (High)
        gemini-4-neon-high           Gemini Neon (High)
        gemini-pro-orchestrator-neon  Orchestrator (Neon)
        gemini-3.8-flash-high        Gemini 3.8 Flash (High)
        Error: Please sign in to view available models.
        """
        #expect(LocalBrain.geminiModels(in: catalog) == [
            "gemini-4-neon-high", "gemini-pro-orchestrator-neon", "gemini-3.8-flash-high",
        ])
        #expect(LocalBrain.geminiModels(in: "Fetching available models...\nError: Please sign in") == [])
    }

    @Test func theSignedInAccountsCatalogIsReadThroughTheCLI() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bin = directory.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = bin.appendingPathComponent(LocalBrain.gemini.command)
        try """
        #!/bin/sh
        cat <<'OUT'
        gemini-4-neon-high           Gemini Neon (High)
        gemini-4-carbon-medium       Gemini Carbon (Medium)
        OUT
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let provider = LocalBrainProvider(
            brain: .gemini, locator: LocalBrainLocator(folders: [bin]), directory: directory
        )
        #expect(try await provider.models() == ["gemini-4-neon-high", "gemini-4-carbon-medium"])
    }

    @Test func itReadsTheGoogleAddressFromTheLoginStatus() async throws {
        #expect(LocalBrain.geminiEmail(in: "Signed in as person@example.com (Google OAuth).\n") == "person@example.com")
        #expect(LocalBrain.geminiEmail(in: "Not signed in.") == nil)

        let locator = try fake(.gemini, printing: "Signed in as person@example.com (Google OAuth).")
        #expect(await locator.geminiLoginStatus() == GeminiLoginStatus(
            installed: true, signedIn: true, email: "person@example.com"
        ))
        #expect(await locator.signInToGemini() == nil)
    }

    @Test func anOlderCLIStillReportsWhetherItsModelsAreSignedIn() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bin = directory.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = bin.appendingPathComponent(LocalBrain.gemini.command)
        try """
        #!/bin/sh
        if [ "$1" = "login" ]; then
          echo 'Error: unexpected argument "login"' >&2
          exit 2
        fi
        echo "gemini-4-neon-high           Gemini Neon (High)"
        echo "gemini-4-carbon-medium       Gemini Carbon (Medium)"
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let status = await LocalBrainLocator(folders: [bin]).geminiLoginStatus()
        #expect(status == GeminiLoginStatus(installed: true, signedIn: true))
    }

    @Test func signInReportsAFailedCLIRun() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bin = directory.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = bin.appendingPathComponent(LocalBrain.gemini.command)
        try """
        #!/bin/sh
        echo 'Google refused the sign-in.' >&2
        exit 1
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let result = await LocalBrainLocator(folders: [bin]).signInToGemini()
        #expect(result?.contains("Google refused the sign-in.") == true)
    }

    @Test func itStreamsAnAnswerThroughItsJSONEvents() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let locator = try fake(.gemini, printing: """
        {"event":"init","conversation_id":"c","init":{"cwd":"/tmp"}}
        {"event":"step_update","step_update":{"step_type":"agent_response","state":"ACTIVE","text_delta":"Hello "}}
        {"event":"step_update","step_update":{"step_type":"agent_response","state":"DONE","text_delta":"there"}}
        {"event":"result","result":{"status":"SUCCESS","response":"Hello there"}}
        """)
        #expect(try await reply(.gemini, locator) == "Hello there")
    }

    @Test func itIsAGeminiMarkedPersonalBuildBrain() {
        let preset = LocalBrain.gemini.preset()
        #expect(preset.name == "Gemini plan")
        #expect(preset.brand == "gemini")
        #expect(preset.requiresKey == false)
        #expect(LocalBrain.gemini.command == "agy")
        #expect(LocalBrain.gemini.package.isEmpty)
        #expect(LocalBrain.gemini.installHint.contains("antigravity.google"))
        #expect(!preset.seesPictures)
        #if MUSTER_PERSONAL_CLI_BRAINS
        #expect(LocalBrain.enabledCases.contains(.gemini))
        #expect(ProviderConfig.presets().contains { $0.id == LocalBrain.gemini.providerID })
        #else
        #expect(!LocalBrain.enabledCases.contains(.gemini))
        #expect(!ProviderConfig.presets().contains { $0.id == LocalBrain.gemini.providerID })
        #endif
    }

    /// Runs the person's real Antigravity sign-in once. Only with MUSTER_LIVE_GEMINI=1.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MUSTER_LIVE_GEMINI"] == "1"))
    func liveGeminiAnswersWithTheSubscription() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = LocalBrainProvider(brain: .gemini, directory: directory)
        let models = try await provider.models()
        #expect(!models.isEmpty)
        var text = ""
        let turns = [
            ChatTurn(role: .system, content: "Answer in two words."),
            ChatTurn(role: .user, content: "Say hello there"),
        ]
        for try await event in provider.stream(model: "", turns: turns) {
            if case let .text(piece) = event { text += piece }
        }
        #expect(text.lowercased().contains("hello"))
    }
}
