import Foundation

/// Muster's own tools for Gemini plan (ADR 0070). Antigravity CLI takes tools only from MCP
/// servers, so each answer gets a private one on the loopback: the CLI's call comes out of the
/// stream as an ordinary `.toolCall`, Muster runs it like any other brain's (fences, approval
/// cards, connectors), and the result goes back as the reply to the call the CLI is waiting on.
enum GeminiTools {
    /// Antigravity names a workspace plugin's server `<plugin>_<server>`, and its tools
    /// `mcp_<plugin>_<server>_<tool>`.
    static let plugin = "muster"
    static let server = "m"
    static var serverID: String { "\(plugin)_\(server)" }
    static var toolPrefix: String { "mcp_\(serverID)_" }

    /// Gemini takes function names of up to 64 characters, prefix included.
    static var longestName: Int { 64 - toolPrefix.count }

    /// Longer prompts would not fit in a process's arguments (1 MB on macOS, environment included).
    static let longestPrompt = 700_000

    /// The name the CLI sees: the tool's own, or a shortened one that stays unique.
    static func exposedName(_ name: String) -> String {
        guard name.count > longestName else { return name }
        // FNV-1a: the same name gives the same alias on every run, which `Hasher` does not.
        let hash = name.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        return String(name.prefix(longestName - 9)) + "_" + String(format: "%08x", hash)
    }

    static let note = """
    Your tools here are the ones named \(toolPrefix)…: when these instructions name a tool, use the \
    one with that ending. They are the only tools that work in this conversation. Your other built-in \
    tools (files, commands, web, browser, subagents, other MCP servers) are switched off: do not try them.
    """

    /// One run's settings. The CLI's own tools stay denied, and so does every other MCP server the
    /// person has: a deny rule beats their saved allow rules. `request-review` is set because an
    /// "always proceed" default would open a server this list does not know.
    static func settings(otherServers: [String]) -> String {
        let deny = ["read_file(*)", "write_file(*)", "read_url(*)", "execute_url(*)", "command(*)"]
            + otherServers.filter { $0 != serverID }.map { "mcp(\($0)/*)" }
        let payload: [String: Any] = [
            "toolPermission": "request-review",
            "permissions": ["allow": ["mcp(\(serverID)/*)"], "deny": deny],
        ]
        let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])
        // Never fall back to an open configuration.
        return data.map { String(decoding: $0, as: UTF8.self) } ?? LocalBrain.geminiChatSettings
    }

    /// The MCP servers the CLI may load besides Muster's: the person's own, the ones their plugins
    /// bring, and any it has listed before. Names only; nothing else in those files is kept.
    static func otherServers(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String] {
        let files = FileManager.default
        let root = home.appendingPathComponent(".gemini")
        func servers(in file: URL) -> [String] {
            #if os(macOS)
            let options: JSONSerialization.ReadingOptions = [.json5Allowed]
            #else
            let options: JSONSerialization.ReadingOptions = []
            #endif
            guard let data = try? Data(contentsOf: file),
                  let object = try? JSONSerialization.jsonObject(with: data, options: options) as? [String: Any],
                  let map = object["mcpServers"] as? [String: Any] else { return [] }
            return Array(map.keys)
        }
        var names = Set(servers(in: root.appendingPathComponent("config/mcp_config.json")))
        let plugins = root.appendingPathComponent("config/plugins")
        for name in (try? files.contentsOfDirectory(atPath: plugins.path)) ?? [] {
            for file in ["mcp_config.json", "mcp.json"] {
                for server in servers(in: plugins.appendingPathComponent(name).appendingPathComponent(file)) {
                    names.formUnion([server, "\(name)_\(server)"])
                }
            }
        }
        names.formUnion((try? files.contentsOfDirectory(atPath: root.appendingPathComponent("antigravity-cli/mcp").path)) ?? [])
        return names.filter { !$0.hasPrefix(".") && $0 != serverID }.sorted()
    }

    static func arguments(model: String, system: String?, prompt: String, settings: String) -> [String] {
        var arguments = [
            "--no-server", "--output-format", "stream-json", "--disable-slash-commands", "--settings", settings,
        ]
        if !model.isEmpty { arguments += ["--model", model] }
        let instructions = [system, note].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        return arguments + ["-p", "Your instructions:\n\(instructions)\n\n---\n\n\(prompt)"]
    }

    /// Writes the plugin that points the CLI at `endpoint` into the run's own folder, readable by
    /// this person only. The person's own Antigravity configuration is never touched.
    static func writePlugin(in folder: URL, endpoint: MCPBridgeEndpoint, tools: [ToolSpec]) throws {
        let files = FileManager.default
        let home = folder.appendingPathComponent(".agents/plugins/\(plugin)")
        try files.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let configuration: [String: Any] = ["mcpServers": [server: [
            "url": endpoint.url.absoluteString,
            "headers": ["Authorization": "Bearer \(endpoint.token)"],
            // A call can wait on an approval card for as long as the person takes.
            "timeoutSeconds": 7 * 24 * 3_600,
            // Schemas up front: otherwise the CLI reads them from files, and file reads are off.
            "tools": Dictionary(tools.map { (exposedName($0.name), ["eager": true]) }) { first, _ in first },
        ]]]
        for (name, object) in [("plugin.json", ["name": plugin] as [String: Any]), ("mcp_config.json", configuration)] {
            let data = try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
            guard files.createFile(
                atPath: home.appendingPathComponent(name).path, contents: data, attributes: [.posixPermissions: 0o600]
            ) else { throw LocalBrainError.failed("Gemini plan: could not write its temporary settings.") }
        }
    }
}

/// One answer's conversation with Antigravity CLI. The process stays alive between tool rounds,
/// because each start costs the person's plan the CLI's whole prompt again. It starts over, from
/// the written-out conversation, when the next round is not simply the result it is waiting for.
final class GeminiToolSession: @unchecked Sendable {
    private let locator: LocalBrainLocator
    private let directory: URL
    private let otherServers: @Sendable () -> [String]
    private let lock = NSLock()
    private var run: GeminiToolRun?

    init(
        locator: LocalBrainLocator, directory: URL,
        otherServers: @escaping @Sendable () -> [String] = { GeminiTools.otherServers() }
    ) {
        self.locator = locator
        self.directory = directory
        self.otherServers = otherServers
    }

    deinit { run?.stop() }

    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let current = lock.withLock { run }
            if let current, current.resume(model: model, turns: turns, tools: tools, continuation: continuation) {
                keep(current, until: continuation)
                return
            }
            current?.stop()
            guard let executable = locator.executable(for: .gemini) else {
                continuation.finish(throwing: LocalBrainError.notInstalled(LocalBrain.gemini.name))
                return
            }
            let next = GeminiToolRun(
                model: model, turns: turns, tools: tools,
                folder: directory.appendingPathComponent("tools-\(UUID().uuidString)"), continuation: continuation
            )
            lock.withLock { run = next }
            keep(next, until: continuation)
            let folders = locator.folders, others = otherServers
            Task.detached { await next.start(executable, folders: folders, otherServers: others()) }
        }
    }

    /// A round that is cancelled takes the process with it; one that ends at a tool call does not.
    private func keep(_ run: GeminiToolRun, until continuation: AsyncThrowingStream<StreamEvent, Error>.Continuation) {
        continuation.onTermination = { [self] reason in
            withExtendedLifetime(self) {
                if case .cancelled = reason { run.stop() }
            }
        }
    }
}

/// One Antigravity process, its private MCP server, and the round it is answering.
final class GeminiToolRun: @unchecked Sendable {
    typealias Continuation = AsyncThrowingStream<StreamEvent, Error>.Continuation
    private struct Waiting {
        let call: ToolCall
        let answer: CheckedContinuation<(text: String, isError: Bool), Never>
    }

    private let model: String
    private let tools: [ToolSpec]
    private let folder: URL
    private let lock = NSLock()
    private var turns: [ChatTurn]
    private var continuation: Continuation?
    /// Words that arrived after a round ended at its tool call; the next round starts with them.
    private var early: [StreamEvent] = []
    private var queue: [Waiting] = []
    /// The call handed to Muster, whose result the CLI is waiting for.
    private var asked: Waiting?
    private var spoke = false
    private var final: String?
    private var failure: String?
    private var log = Data()
    private var openPipes = 2
    private var exitStatus: Int32?
    private var over = false
    private var process: Process?
    private var bridge: MusterMCPBridge?

    /// Lets words already on their way through the pipe land before the round ends at its call.
    private static let settle: DispatchTimeInterval = .milliseconds(100)

    init(model: String, turns: [ChatTurn], tools: [ToolSpec], folder: URL, continuation: Continuation) {
        self.model = model
        self.turns = turns
        self.tools = tools
        self.folder = folder
        self.continuation = continuation
    }

    // MARK: Starting and stopping

    func start(_ executable: URL, folders: [URL], otherServers: [String]) async {
        do {
            let (system, prompt) = LocalBrain.prompt(from: turns)
            guard (system ?? "").utf8.count + prompt.utf8.count < GeminiTools.longestPrompt else {
                // Worded so the answer loop compacts the conversation and tries again.
                throw ProviderError.stream("Gemini plan: prompt is too long.")
            }
            let names = Dictionary(tools.map { (GeminiTools.exposedName($0.name), $0.name) }) { first, _ in first }
            let exposed = tools.map { tool in
                var tool = tool
                tool.name = GeminiTools.exposedName(tool.name)
                return tool
            }
            let bridge = try await MusterMCPBridge.start(
                listTools: { _ in exposed },
                callTool: { [weak self] _, name, arguments in
                    guard let self else { return ("Muster stopped this answer.", true) }
                    return await self.ask(names[name] ?? name, arguments)
                }
            )
            try GeminiTools.writePlugin(in: folder, endpoint: bridge.endpoint(for: UUID()), tools: tools)
            let process = Process()
            process.executableURL = executable
            process.arguments = GeminiTools.arguments(
                model: model, system: system, prompt: prompt, settings: GeminiTools.settings(otherServers: otherServers)
            )
            process.environment = LocalBrainRun.environment(adding: [:], folders: folders)
            process.currentDirectoryURL = folder
            process.standardInput = FileHandle.nullDevice
            let out = Pipe(), err = Pipe()
            process.standardOutput = out
            process.standardError = err
            process.terminationHandler = { process in self.exited(process.terminationStatus) }

            // Under the lock, so a stop that arrives now either prevents the start or finds a
            // process to end.
            let started = try lock.withLock { () throws -> Bool in
                guard !over else { return false }
                try process.run()
                self.process = process
                self.bridge = bridge
                return true
            }
            guard started else {
                bridge.stop()
                try? FileManager.default.removeItem(at: folder)
                return
            }
            read(out, label: "app.muster.gemini-output") { line in self.take(line) }
            read(err, label: "app.muster.gemini-log") { line in
                self.lock.withLock { self.log.append(contentsOf: line + [0x0A]) }
            }
        } catch {
            let shown = error is LocalBrainError || error is ProviderError
                ? error : LocalBrainError.failed("Gemini plan could not start: \(error.localizedDescription)")
            end(throwing: shown)
        }
    }

    func stop() { end(throwing: CancellationError()) }

    /// Ends the run once: the round hears why, the CLI stops, and its folder and server go.
    private func end(throwing error: Error?) {
        let left = lock.withLock { () -> (Continuation?, [Waiting], Process?, MusterMCPBridge?)? in
            guard !over else { return nil }
            over = true
            defer { continuation = nil; queue = []; asked = nil; process = nil; bridge = nil }
            return (continuation, queue + [asked].compactMap { $0 }, process, bridge)
        }
        guard let (round, waiting, process, bridge) = left else { return }
        for call in waiting { call.answer.resume(returning: ("Muster stopped this answer.", true)) }
        if let process, process.isRunning { process.terminate() }
        bridge?.stop()
        try? FileManager.default.removeItem(at: folder)
        round?.finish(throwing: error)
    }

    // MARK: Tool calls

    /// The CLI called a tool: hold its request until Muster has the result.
    private func ask(_ name: String, _ arguments: [String: JSONValue]) async -> (text: String, isError: Bool) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let written = (try? encoder.encode(arguments)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        let call = ToolCall(id: "gemini-\(UUID().uuidString)", name: name, arguments: written)
        return await withCheckedContinuation { answer in
            let accepted = lock.withLock { () -> Bool in
                guard !over else { return false }
                queue.append(Waiting(call: call, answer: answer))
                handOver()
                return true
            }
            if !accepted { answer.resume(returning: ("Muster stopped this answer.", true)) }
        }
    }

    /// Ends the round at the next waiting call. Called with the lock held.
    private func handOver() {
        guard asked == nil, continuation != nil, !queue.isEmpty else { return }
        let next = queue.removeFirst()
        asked = next
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.settle) {
            let round = self.lock.withLock { () -> Continuation? in
                defer { self.continuation = nil }
                return self.over ? nil : self.continuation
            }
            round?.yield(.toolCall(next.call))
            round?.finish()
        }
    }

    /// Carries on with the same process when these turns are the last ones plus the result it is
    /// waiting for. The harness's own notes travel with the result; anything else, such as words
    /// the person wrote meanwhile, needs a fresh start so it is not read as a tool's output.
    func resume(model: String, turns: [ChatTurn], tools: [ToolSpec], continuation: Continuation) -> Bool {
        let resumed = lock.withLock { () -> (Waiting, String)? in
            guard !over, exitStatus == nil, self.continuation == nil, let asked,
                  model == self.model, tools == self.tools,
                  turns.count >= self.turns.count + 2, Array(turns.prefix(self.turns.count)) == self.turns
            else { return nil }
            let added = turns.dropFirst(self.turns.count)
            guard added.first?.toolCalls.map(\.id) == [asked.call.id],
                  let result = added.dropFirst().first, result.role == .tool, result.toolCallID == asked.call.id
            else { return nil }
            let notes = added.dropFirst(2)
            guard notes.allSatisfy({ $0.role == .user && $0.content?.hasPrefix("[Muster harness]") == true }) else { return nil }
            self.turns = turns
            self.asked = nil
            self.continuation = continuation
            spoke = false
            for event in early { spoke = true; continuation.yield(event) }
            early = []
            return (asked, ([result.content ?? ""] + notes.compactMap(\.content)).joined(separator: "\n\n"))
        }
        guard let (waiting, text) = resumed else { return false }
        waiting.answer.resume(returning: (text, false))
        lock.withLock { handOver() }
        return true
    }

    // MARK: Reading the CLI

    /// One reader per pipe, each to EOF, handing over whole lines.
    private func read(_ pipe: Pipe, label: String, line handle: @escaping @Sendable (Data) -> Void) {
        let file = pipe.fileHandleForReading
        DispatchQueue(label: label).async {
            var buffer = Data()
            while true {
                let data = file.availableData
                guard !data.isEmpty else { break }
                buffer.append(data)
                while let newline = buffer.firstIndex(of: 0x0A) {
                    handle(Data(buffer[buffer.startIndex..<newline]))
                    buffer.removeSubrange(buffer.startIndex...newline)
                }
            }
            if !buffer.isEmpty { handle(buffer) }
            self.lock.withLock { self.openPipes -= 1 }
            self.finishIfComplete()
        }
    }

    private func take(_ line: Data) {
        let parsed = LocalBrain.gemini.parse(String(decoding: line, as: UTF8.self))
        lock.withLock {
            switch parsed {
            case let .text(text):
                if let continuation {
                    spoke = true
                    continuation.yield(.text(text))
                } else {
                    early.append(.text(text))
                }
            case let .final(text): final = text
            case let .failure(message): failure = message
            // Its tool steps are Muster's own calls, which already have their cards.
            case .tool, .thinking, .usage, .ignore: break
            }
        }
    }

    private func exited(_ status: Int32) {
        lock.withLock { exitStatus = status }
        finishIfComplete()
    }

    /// Answers once the process exited and both pipes closed.
    private func finishIfComplete() {
        let problem = lock.withLock { () -> (done: Bool, message: String?) in
            guard !over, openPipes == 0, let status = exitStatus else { return (false, nil) }
            if let failure { return (true, failure) }
            if !spoke, let final, !final.isEmpty {
                spoke = true
                continuation?.yield(.text(final))
            }
            return (true, spoke ? nil : Self.silence(log: String(decoding: log, as: UTF8.self), status: status))
        }
        guard problem.done else { return }
        end(throwing: problem.message.map(LocalBrainError.failed))
    }

    /// Why a run said nothing at all.
    static func silence(log: String, status: Int32) -> String {
        if log.contains("unknown setting") || log.contains("unknown flag") || log.contains("flag provided but not defined") {
            return "Gemini plan: update Antigravity CLI (run `agy update` in Terminal) to use tools in Muster, then try again."
        }
        if log.contains("auto-denied") {
            return "Gemini plan: it reached for a tool that is switched off here and stopped without answering. Try again."
        }
        let last = log.split(separator: "\n").last.map(String.init)
        return "Gemini plan: " + (last ?? (status == 0 ? "it returned an empty reply. Try again." : "exit status \(status)"))
    }
}
