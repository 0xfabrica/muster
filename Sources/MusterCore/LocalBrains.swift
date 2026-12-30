import Foundation

/// A brain the person already runs on this Mac: a coding agent's own command-line tool, signed in
/// with the person's own account. Muster starts it in its documented headless mode, in an empty
/// folder, with every tool of its own switched off, so the teammate only chats (ADR 0034).
public enum LocalBrain: String, CaseIterable, Sendable {
    case claudeCode, openCode, codex, gemini

    /// Local CLI brains exposed in this build. Public builds include only open-source CLIs
    /// (`OpenCode`). Consumer-plan CLIs (`Claude Code`, `Codex`, and `Gemini plan` through the
    /// Antigravity CLI) require opting in at build time via `-DMUSTER_PERSONAL_CLI_BRAINS` for
    /// personal local builds (ADR 0034, ADR 0070).
    public static var enabledCases: [LocalBrain] {
        #if MUSTER_PERSONAL_CLI_BRAINS
        return Self.allCases
        #else
        return [.openCode]
        #endif
    }

    public var isEnabledInBuild: Bool { Self.enabledCases.contains(self) }

    public var providerID: UUID {
        switch self {
        case .claudeCode: UUID(uuidString: "5C1A0DE0-0C1A-4B7E-9F2A-61D3C0DE5A01")!
        case .openCode: UUID(uuidString: "0BE7C0DE-7A3B-4C55-8E10-2F9D0C0E5A02")!
        case .codex: UUID(uuidString: "C0DE0C0D-E5A0-4B3E-9D21-7F4A0C0E5A03")!
        case .gemini: UUID(uuidString: "6E41E1C0-4D00-4A0B-9E7A-7C0F1E2D5A04")!
        }
    }

    public var name: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .openCode: "OpenCode"
        case .codex: "Codex"
        case .gemini: "Gemini plan"
        }
    }

    /// The command on the Mac.
    public var command: String {
        switch self {
        case .claudeCode: "claude"
        case .openCode: "opencode"
        case .codex: "codex"
        case .gemini: "agy"
        }
    }

    /// The package its own updater publishes, for the "update available" line.
    public var package: String {
        switch self {
        case .claudeCode: "@anthropic-ai/claude-code"
        case .openCode: "opencode-ai"
        case .codex: "@openai/codex"
        // Antigravity updates itself from antigravity.google; it is not an npm package.
        case .gemini: ""
        }
    }

    /// How the person installs this tool when it is missing. Its own site when there is no npm
    /// package to name.
    public var installHint: String {
        package.isEmpty ? "antigravity.google/docs/install" : "npm i -g \(package)"
    }

    /// What it runs to update itself.
    public var updateArguments: [String] {
        switch self {
        case .claudeCode: ["update"]
        case .openCode: ["upgrade"]
        case .codex: ["update"]
        case .gemini: ["update"]
        }
    }

    public var defaultModel: String {
        switch self {
        case .claudeCode: "claude-sonnet-5-6"
        case .openCode: Self.openCodeAutoFreeModel
        // Empty until ~/.codex/config.toml or models_cache.json supplies the account's exact model.
        case .codex: ""
        // Empty until `agy models` supplies the signed-in account's catalog, or let agy choose.
        case .gemini: ""
        }
    }

    /// Sentinel stored for an OpenCode teammate that should always use a current free model.
    public static let openCodeAutoFreeModel = "opencode/auto-free"

    /// Exact Claude Code model IDs used as fallback when ~/.claude/cache/model-catalog is absent.
    /// Every entry is an explicit version so the UI never hides which Opus/Sonnet/Fable/Haiku runs.
    public static let claudeCodeFallbackModels: [String] = [
        "claude-opus-5-6",
        "claude-sonnet-5-6",
        "claude-opus-5-5",
        "claude-sonnet-5-5",
        "claude-fable-5-2",
        "claude-haiku-5-5",
        "claude-fable-5-1",
        "claude-haiku-4-5-20251001",
        "claude-sonnet-5",
        "claude-opus-5",
        "claude-fable-5",
        "claude-opus-4-8",
        "claude-opus-4-7",
        "claude-opus-4-6",
        "claude-sonnet-4-6",
    ]

    /// Models to offer in the teammate editor; the person can type any other.
    public var suggestedModels: [String] {
        switch self {
        case .claudeCode: Self.claudeCodeFallbackModels
        case .openCode: [Self.openCodeAutoFreeModel]
        case .codex: []
        case .gemini: []
        }
    }

    /// Reads the exact, enabled Claude models from Claude Code's freshest local model catalog
    /// (`~/.claude/cache/model-catalog/*.json`), falling back to `claudeCodeFallbackModels`.
    public static func claudeCodeModels(home: URL) -> [String] {
        let dir = home
            .appendingPathComponent(".claude", isDirectory: true)
            .appendingPathComponent("cache", isDirectory: true)
            .appendingPathComponent("model-catalog", isDirectory: true)
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return claudeCodeFallbackModels
        }

        var best: (timestamp: Double, models: [String])?
        for url in urls where url.pathExtension.lowercased() == "json" {
            guard let data = try? Data(contentsOf: url),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let catalog = root["catalog"] as? [String: Any],
                  let config = catalog["config"] as? [String: Any],
                  let entries = config["models"] as? [[String: Any]],
                  !entries.isEmpty
            else { continue }

            var ids: [String] = []
            var seen = Set<String>()
            for entry in entries {
                if entry["disabled"] as? Bool == true { continue }
                guard let id = entry["id"] as? String else { continue }
                let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
                ids.append(trimmed)
            }
            guard !ids.isEmpty else { continue }

            let fetchedAt: Double
            if let ms = root["fetchedAt"] as? Double {
                fetchedAt = ms
            } else if let ms = root["fetchedAt"] as? Int {
                fetchedAt = Double(ms)
            } else {
                let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
                fetchedAt = mtime * 1000
            }
            if best == nil || fetchedAt > best!.timestamp {
                best = (fetchedAt, ids)
            }
        }
        return best?.models ?? claudeCodeFallbackModels
    }

    /// Reads the models Codex CLI cached for the signed-in account (`~/.codex/models_cache.json`)
    /// plus any explicit default in `~/.codex/config.toml`.
    public static func codexModels(home: URL) -> [String] {
        let codexDir = home.appendingPathComponent(".codex", isDirectory: true)
        var found: [String] = []
        if let configText = try? String(contentsOf: codexDir.appendingPathComponent("config.toml"), encoding: .utf8) {
            for line in configText.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("model"), !trimmed.hasPrefix("model_") else { continue }
                if let eq = trimmed.firstIndex(of: "=") {
                    let value = trimmed[trimmed.index(after: eq)...]
                        .trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'"))
                    if !value.isEmpty { found.append(value) }
                }
            }
        }
        if let data = try? Data(contentsOf: codexDir.appendingPathComponent("models_cache.json")) {
            found += ProviderModels.parseChatModels(from: data)
        }
        var seen = Set<String>()
        return found.filter { seen.insert($0).inserted }
    }

    /// Upgrades a legacy bare Claude family alias ("opus", "sonnet", "haiku", "fable") or empty
    /// string to the newest exact versioned ID in `available`, while preserving explicit model IDs
    /// like "claude-fable-5-1" or "claude-opus-4-8" verbatim.
    public static func resolveClaudeCodeExactModel(_ model: String, available: [String] = claudeCodeFallbackModels) -> String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let catalog = available.isEmpty ? claudeCodeFallbackModels : available
        if trimmed.isEmpty {
            return catalog.first(where: { $0.lowercased().hasPrefix("claude-sonnet-") }) ?? catalog[0]
        }
        let lower = trimmed.lowercased()
        guard ["opus", "sonnet", "haiku", "fable"].contains(lower) else { return trimmed }
        if let match = catalog.first(where: { $0.lowercased().hasPrefix("claude-\(lower)-") }) {
            return match
        }
        return claudeCodeFallbackModels.first(where: { $0.lowercased().hasPrefix("claude-\(lower)-") }) ?? trimmed
    }

    /// True when `model` is a bare Claude Code family alias rather than an exact versioned ID.
    public static func isClaudeCodeFamilyAlias(_ model: String) -> Bool {
        ["opus", "sonnet", "haiku", "fable"].contains(model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    public static func isOpenCodeFreeSelection(_ model: String) -> Bool {
        let id = model.lowercased()
        return id == openCodeAutoFreeModel || id == "opencode/big-pickle" || id.hasSuffix("-free")
    }

    public static func isLegacyOpenCodeDefault(_ model: String) -> Bool {
        ["opencode/big-pickle", "opencode/flint-40b-free", "opencode/glm-5.3-flash-free"].contains(model.lowercased())
    }

    /// Resolves auto-free, and replaces a retired free choice with the newest current free model.
    public static func resolvedOpenCodeFreeModel(selected: String, available: [String]) -> String? {
        guard !available.isEmpty else { return nil }
        if selected == openCodeAutoFreeModel || isOpenCodeFreeSelection(selected) && !available.contains(selected) {
            return available[0]
        }
        return selected
    }

    /// A provider error can recommend its replacement before the catalog cache catches up.
    public static func deprecatedOpenCodeFreeReplacement(in message: String) -> String? {
        deprecatedOpenCodeFreeModels(in: message)?.replacement
    }

    public static func deprecatedOpenCodeFreeModels(in message: String) -> (expired: String, replacement: String)? {
        let pattern = #"(?i)model\s+([a-z0-9._/-]+)\s+has been deprecated\.\s*use\s+([a-z0-9._/-]+)\s+instead"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: message, range: NSRange(message.startIndex..., in: message)),
              let expiredRange = Range(match.range(at: 1), in: message),
              let replacementRange = Range(match.range(at: 2), in: message) else { return nil }
        let expired = String(message[expiredRange])
        let rawReplacement = String(message[replacementRange])
        guard rawReplacement.lowercased().contains("free") else { return nil }
        return (
            expired.contains("/") ? expired : "opencode/\(expired)",
            rawReplacement.contains("/") ? rawReplacement : "opencode/\(rawReplacement)"
        )
    }

    /// Extracts currently active, zero-input-cost OpenCode models from `opencode models --verbose`.
    public static func currentFreeOpenCodeModels(in output: String) -> [String] {
        let lines = output.components(separatedBy: .newlines)
        var models: [(id: String, release: String)] = []
        var index = 0
        while index < lines.count {
            let header = lines[index]
            guard header.hasPrefix("opencode/") else { index += 1; continue }
            let id = header
            index += 1
            var objectLines: [String] = []
            while index < lines.count, !lines[index].hasPrefix("opencode/") {
                objectLines.append(lines[index])
                index += 1
            }
            guard let firstBrace = objectLines.firstIndex(where: { $0.contains("{") }) else { continue }
            let json = objectLines[firstBrace...].joined(separator: "\n")
            guard let data = json.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  object["providerID"] as? String == "opencode",
                  object["status"] as? String == "active",
                  let costs = object["cost"] as? [String: Any],
                  let input = costs["input"] as? NSNumber, input.doubleValue == 0,
                  let output = costs["output"] as? NSNumber, output.doubleValue == 0,
                  let cache = costs["cache"] as? [String: Any],
                  let cacheRead = cache["read"] as? NSNumber, cacheRead.doubleValue == 0,
                  let cacheWrite = cache["write"] as? NSNumber, cacheWrite.doubleValue == 0,
                  let capabilities = object["capabilities"] as? [String: Any],
                  capabilities["toolcall"] as? Bool == true else { continue }
            models.append((id, object["release_date"] as? String ?? ""))
        }
        return models.sorted {
            if $0.release != $1.release { return $0.release > $1.release }
            return $0.id.localizedStandardCompare($1.id) == .orderedAscending
        }.map(\.id)
    }

    /// Model slugs from `agy models`, one `<slug>  <display name>` per line. Status and sign-in
    /// lines are skipped; an older CLI prints the catalog without a heading, a newer one includes
    /// one. The model id is the first word, so display names with spaces do not change it.
    public static func geminiModels(in output: String) -> [String] {
        var models: [String] = []
        var seen = Set<String>()
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let lower = line.lowercased()
            guard !["fetching", "error", "please", "available", "warning", "failed", "not "].contains(where: lower.hasPrefix)
            else { continue }
            guard let first = line.split(whereSeparator: \.isWhitespace).first else { continue }
            let slug = String(first)
            guard slug.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }),
                  slug.contains(where: \.isNumber)
                    || slug.hasPrefix("gemini-") || slug.hasPrefix("claude-") || slug.hasPrefix("gpt-"),
                  seen.insert(slug).inserted
            else { continue }
            models.append(slug)
        }
        return models
    }

    /// The account line from `agy login --status`: "Signed in as name@example.com (Google
    /// OAuth)." The address is only for showing who is connected; Muster stores no token.
    public static func geminiEmail(in output: String) -> String? {
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let start = line.range(of: "Signed in as ") else { continue }
            let rest = line[start.upperBound...].trimmingCharacters(in: .whitespaces)
            let email = rest.firstIndex(of: "(").map { rest[..<$0].trimmingCharacters(in: .whitespaces) } ?? rest
            if !email.isEmpty { return String(email) }
        }
        return nil
    }

    /// Anthropic's terms keep a Claude subscription to Anthropic's own apps; this is for the
    /// person on their own Mac, never for a build that goes to anyone else.
    public var personalUseOnly: Bool { self == .claudeCode }

    /// Claude Code only runs with the teammate in full access: that is the one way the plan can
    /// read, edit and run in the project from Muster (ADR 0034). Approvals need the API instead.
    public var requiresFullAccess: Bool { self == .claudeCode }

    /// Whether Muster's own tools reach it when it is not working with its own (ADR 0070). The
    /// others only talk there.
    public var takesMusterTools: Bool { self == .gemini }

    public init?(providerID: UUID) {
        guard let brain = Self.allCases.first(where: { $0.providerID == providerID }) else { return nil }
        self = brain
    }

    public func preset() -> ProviderConfig {
        ProviderConfig(
            id: providerID, name: name, baseURL: URL(string: "muster-local://\(command)")!,
            defaultModel: defaultModel, requiresKey: false
        )
    }

    /// How a turn runs: chatting with every tool off, or working in the project with the brain's
    /// own tools (a full-access teammate on Claude Code, ADR 0034).
    public enum Access: Sendable {
        case chat
        case ownTools
    }

    /// Everything after the command. The prompt goes in on standard input for Claude Code and as
    /// the message for OpenCode. Pictures go inline to Claude Code (`inlinePictures`) and as
    /// files to OpenCode (`files`). When `mcpBridge` is provided in `.ownTools` mode, the CLI is
    /// wired to Muster's loopback MCP bridge (ADR 0057).
    public func arguments(
        model: String, system: String?, prompt: String,
        inlinePictures: Bool = false, files: [URL] = [], access: Access = .chat,
        claudeMCPConfigPath: String? = nil, mcpBridge: MCPBridgeEndpoint? = nil
    ) -> [String] {
        switch self {
        case .claudeCode:
            var arguments = [
                "-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                "--disable-slash-commands", "--no-session-persistence",
            ]
            switch access {
            case .chat:
                // No tools, no MCP servers, no user settings or hooks, nothing remembered after.
                arguments += ["--tools", "", "--strict-mcp-config", "--setting-sources", "local"]
            case .ownTools:
                // The project itself, its own tools and no permission prompts: a full-access
                // teammate working there (ADR 0034). Strict MCP config allows only Muster's bridge.
                arguments += [
                    "--permission-mode", "bypassPermissions", "--dangerously-skip-permissions",
                    "--strict-mcp-config", "--setting-sources", "local",
                ]
                if let claudeMCPConfigPath {
                    arguments += ["--mcp-config", claudeMCPConfigPath]
                }
            }
            if !model.isEmpty { arguments += ["--model", model] }
            // Pictures need the JSON form of the message on standard input.
            if inlinePictures { arguments += ["--input-format", "stream-json"] }
            if let system, !system.isEmpty {
                // Chatting replaces the coding prompt; working in a project keeps it and appends.
                arguments += access == .chat
                    ? ["--system-prompt", system]
                    : ["--append-system-prompt", system]
            }
            return arguments
        case .openCode:
            // Errors only reach its log; it retries them quietly, so Muster reads the log too.
            var arguments = ["run", "--format", "json", "--print-logs", "--log-level", "ERROR"]
            if access == .chat { arguments.insert("--pure", at: 3) }
            if !model.isEmpty { arguments += ["-m", model] }
            let message = system.map { $0.isEmpty ? prompt : "Your instructions:\n\($0)\n\n---\n\n\(prompt)" } ?? prompt
            // A prompt beginning with `-` would otherwise be parsed as an OpenCode CLI flag.
            let safeMessage = message.hasPrefix("-") ? " " + message : message
            // Files after the message: the option takes every word after it.
            return arguments + [safeMessage] + files.flatMap { ["-f", $0.path] }
        case .codex:
            var arguments: [String]
            switch access {
            case .chat:
                // Its own tools off, read-only, none of the person's config, plugins or saved sessions:
                // the teammate chats and Muster's tools stay fenced (ADR 0006, ADR 0044).
                arguments = [
                    "exec", "--json", "--skip-git-repo-check", "--ephemeral", "--ignore-user-config", "--ignore-rules",
                    "-s", "read-only", "--color", "never",
                ]
                for feature in ["shell_tool", "apps", "plugins", "remote_plugin", "browser_use", "browser_use_external",
                                "in_app_browser", "computer_use"] {
                    arguments += ["--disable", feature]
                }
                arguments += ["-c", "tools.web_search=false"]
            case .ownTools:
                // Full-access project mode: Codex works in the configured project folder with its
                // own coding tools and no interactive approval stalls.
                arguments = [
                    "exec", "--json", "--full-auto", "--skip-git-repo-check", "--ephemeral", "--color", "never",
                ]
                if let mcpBridge {
                    arguments += [
                        "-c", "mcp_servers.muster.url=\"\(mcpBridge.url.absoluteString)\"",
                        "-c", "mcp_servers.muster.bearer_token_env_var=\"MUSTER_MCP_TOKEN\"",
                    ]
                }
            }
            if !model.isEmpty { arguments += ["-m", model] }
            arguments += files.flatMap { ["-i", $0.path] }
            let message = system.map { $0.isEmpty ? prompt : "Your instructions:\n\($0)\n\n---\n\n\(prompt)" } ?? prompt
            return arguments + ["--", message]
        case .gemini:
            // Headless JSON mode is the public interface of Google's Antigravity CLI. Chat turns
            // deny every documented tool namespace for this one run (deny beats any user allow
            // rule), so the teammate talks and Muster's own fenced tools remain the only ones.
            var arguments = ["--output-format", "stream-json", "--disable-slash-commands"]
            if access == .chat {
                arguments += ["--settings", Self.geminiChatSettings]
            } else {
                arguments += ["--dangerously-skip-permissions"]
            }
            if !model.isEmpty { arguments += ["--model", model] }
            let message = system.map { $0.isEmpty ? prompt : "Your instructions:\n\($0)\n\n---\n\n\(prompt)" } ?? prompt
            // A prompt beginning with `-` would otherwise be parsed as an agy CLI flag.
            let safeMessage = message.hasPrefix("-") ? "\n" + message : message
            return arguments + ["-p", safeMessage]
        }
    }

    /// Added to the inherited environment (chat-only defaults).
    public var environment: [String: String] {
        environment(for: .chat)
    }

    /// Added to the inherited environment for the requested access mode and optional MCP bridge.
    public func environment(for access: Access, mcpBridge: MCPBridgeEndpoint? = nil) -> [String: String] {
        switch (self, access) {
        case (.openCode, .chat):
            return ["OPENCODE_CONFIG_CONTENT": Self.openCodeConfig]
        case (.openCode, .ownTools):
            guard let mcpBridge else { return [:] }
            let config: [String: Any] = [
                "mcp": [
                    "muster": [
                        "type": "remote",
                        "url": mcpBridge.url.absoluteString,
                        "headers": ["Authorization": "Bearer \(mcpBridge.token)"],
                    ],
                ],
            ]
            if let data = try? JSONSerialization.data(withJSONObject: config, options: [.withoutEscapingSlashes]) {
                return ["OPENCODE_CONFIG_CONTENT": String(decoding: data, as: UTF8.self)]
            }
            return [:]
        case (.codex, .ownTools):
            guard let mcpBridge else { return [:] }
            return ["MUSTER_MCP_TOKEN": mcpBridge.token]
        default:
            return [:]
        }
    }

    /// Every tool off but `read`: OpenCode's free models refuse a session with no tool at all
    /// ("free usage limit reached"), and `read` is the one that keeps the session accepted. The
    /// brain starts in an empty folder and reads outside it are denied, so the teammate still
    /// reaches nothing of the person's (ADR 0006, ADR 0034).
    ///
    /// Off by the wildcard, not by name: OpenCode allows every tool it is not told about, so a list
    /// of names left `websearch` on in 1.19.5, and would leave on whatever tool, plugin or MCP
    /// server comes next. Its rules go in order and the last match wins, so `read` comes after.
    static let openCodeConfig = #"""
    {
      "tools": { "*": false, "read": true },
      "permission": { "external_directory": "deny" }
    }
    """#

    /// All tool namespaces Antigravity CLI documents, denied for a chat-only turn. Its global
    /// settings may allow some of these; a deny rule always wins.
    static let geminiChatSettings = #"""
    {"permissions":{"deny":["read_file(*)","write_file(*)","read_url(*)","execute_url(*)","command(*)","mcp(*)"]}}
    """#

    public var readsPromptFromStandardInput: Bool { self == .claudeCode }

    /// What goes in on standard input: the prompt, or with pictures one user message in Claude
    /// Code's JSON input form.
    public func standardInput(prompt: String, images: [TurnImage]) -> Data {
        guard self == .claudeCode, !images.isEmpty else { return Data(prompt.utf8) }
        var content: [[String: Any]] = [["type": "text", "text": prompt]]
        content += images.map { ["type": "image", "source": ["type": "base64", "media_type": $0.mediaType, "data": $0.data.base64EncodedString()]] }
        let line: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
        return ((try? JSONSerialization.data(withJSONObject: line)) ?? Data()) + Data("\n".utf8)
    }

    /// One line of its JSON output.
    public enum Line: Equatable, Sendable {
        /// Words to add to the reply as they arrive.
        case text(String)
        /// The model reasoning before it answers.
        case thinking(String)
        /// A tool action performed by the local CLI brain in `.ownTools` mode.
        case tool(name: String, detail: String)
        case usage(used: Double, resetsAt: Date?, weekly: Double?, weeklyResetsAt: Date?)
        /// The whole reply, given at the end; used only if no words arrived before it.
        case final(String)
        case failure(String)
        case ignore
    }

    public func parse(_ line: String) -> Line {
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              // Claude Code, OpenCode and Codex name the field `type`; Antigravity names it
              // `event`. Both carry one string that selects the shape below.
              let type = (object["type"] as? String) ?? (object["event"] as? String)
        else { return .ignore }
        switch self {
        case .claudeCode:
            if type == "stream_event", let event = object["event"] as? [String: Any],
               event["type"] as? String == "content_block_delta",
               let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
               let text = delta["text"] as? String {
                return .text(text)
            }
            if type == "stream_event", let event = object["event"] as? [String: Any],
               let delta = event["delta"] as? [String: Any], delta["type"] as? String == "thinking_delta",
               let thought = delta["thinking"] as? String {
                return .thinking(thought)
            }
            if type == "assistant", let message = object["message"] as? [String: Any],
               let content = message["content"] as? [[String: Any]],
               let block = content.first(where: { ($0["type"] as? String) == "tool_use" }),
               let name = block["name"] as? String, !name.isEmpty {
                let detail = Self.toolDetail(from: block["input"] as? [String: Any])
                return .tool(name: name, detail: detail)
            }
            if type == "rate_limit_event", let info = object["rate_limit_info"] as? [String: Any] {
                let windows = info["unifiedWindows"] as? [String: Any]
                let window = (windows?["five_hour"] ?? windows?.values.first) as? [String: Any]
                guard let used = window?["utilization"] as? Double else { return .ignore }
                // Each window may say when it resets; the five-hour one falls back to the event's.
                func reset(_ value: Any?) -> Date? { (value as? Double).map { Date(timeIntervalSince1970: $0) } }
                let resets = reset(window?["resetsAt"]) ?? reset(info["resetsAt"])
                let week = windows?["seven_day"] as? [String: Any]
                return .usage(
                    used: used, resetsAt: resets,
                    weekly: week?["utilization"] as? Double, weeklyResetsAt: reset(week?["resetsAt"])
                )
            }
            if type == "result" {
                let result = object["result"] as? String ?? ""
                if object["is_error"] as? Bool == true { return .failure(result.isEmpty ? "Claude Code stopped with an error." : result) }
                return .final(result)
            }
            return .ignore
        case .openCode:
            if type == "text", let part = object["part"] as? [String: Any], let text = part["text"] as? String {
                return .text(text)
            }
            if type == "tool_use", let part = object["part"] as? [String: Any],
               let tool = part["tool"] as? String, !tool.isEmpty {
                let input = (part["state"] as? [String: Any])?["input"] as? [String: Any]
                return .tool(name: tool, detail: Self.toolDetail(from: input))
            }
            if type == "error" {
                let error = object["error"] as? [String: Any]
                let message = (error?["data"] as? [String: Any])?["message"] as? String ?? error?["name"] as? String
                return .failure(message ?? "OpenCode stopped with an error.")
            }
            return .ignore
        case .codex:
            // Whole items as they complete: its answer, its reasoning, and project tool actions.
            if type == "item.started", let item = object["item"] as? [String: Any] {
                if item["type"] as? String == "command_execution", let cmd = item["command"] as? String, !cmd.isEmpty {
                    return .tool(name: "Bash", detail: cmd)
                }
            }
            if type == "item.completed", let item = object["item"] as? [String: Any] {
                let itemType = item["type"] as? String
                if let text = item["text"] as? String {
                    switch itemType {
                    case "agent_message": return .text(text)
                    case "reasoning": return .thinking(text)
                    default: break
                    }
                }
                if itemType == "file_change", let changes = item["changes"] as? [[String: Any]],
                   let path = changes.first?["path"] as? String, !path.isEmpty {
                    return .tool(name: "Edit", detail: path)
                }
                if itemType == "mcp_tool_call", let tool = item["tool"] as? String, !tool.isEmpty {
                    return .tool(name: tool, detail: "")
                }
            }
            if type == "turn.failed" {
                let raw = (object["error"] as? [String: Any])?["message"] as? String ?? ""
                // The service's own error comes as JSON inside the message; its words are what matter.
                let inner = raw.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                let said = (inner?["error"] as? [String: Any])?["message"] as? String
                return .failure("Codex: " + (said ?? (raw.isEmpty ? "it stopped with an error." : raw)))
            }
            return .ignore
        case .gemini:
            // Antigravity's stream: partial words arrive in agent_response step updates; the
            // terminal result carries the whole answer and its status.
            if type == "step_update", let update = object["step_update"] as? [String: Any] {
                if update["step_type"] as? String == "agent_response",
                   let text = update["text_delta"] as? String {
                    return .text(text)
                }
                if update["step_type"] as? String == "tool",
                   update["state"] as? String == "DONE",
                   let name = update["tool_name"] as? String, !name.isEmpty {
                    let info = update["tool_info"] as? [String: Any]
                    let input = info?["parameters"] as? [String: Any]
                    return .tool(name: name, detail: Self.toolDetail(from: input))
                }
                return .ignore
            }
            if type == "result", let result = object["result"] as? [String: Any] {
                let status = (result["status"] as? String ?? "").uppercased()
                if status == "SUCCESS" { return .final(result["response"] as? String ?? "") }
                let reason = (result["error"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return .failure(Self.geminiFailure(reason, status: status))
            }
            return .ignore
        }
    }

    private static func geminiFailure(_ reason: String, status: String) -> String {
        let lower = reason.lowercased()
        if lower.contains("authentication required") || lower.contains("not logged") || lower.contains("sign in") {
            return "Gemini plan: sign in to Antigravity CLI in Terminal with your Google account, then try again."
        }
        return "Gemini plan: " + (reason.isEmpty ? "Antigravity stopped with \(status.lowercased())." : reason)
    }

    private static func toolDetail(from input: [String: Any]?) -> String {
        guard let input else { return "" }
        for key in ["file_path", "filePath", "path", "CommandLine", "command", "pattern", "glob", "url", "query"] {
            if let value = input[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return ""
    }

    /// A line of its log that means the answer will not come: OpenCode keeps retrying a
    /// provider that refused (a used-up free plan, a wrong key) without saying so on its output.
    public func failure(inLog line: String) -> String? {
        guard self == .openCode, line.contains("level=ERROR"), let start = line.range(of: "error.error=\"") else { return nil }
        var message = line[start.upperBound...].prefix { $0 != "\"" }
        if let colon = message.range(of: "Error: "), message[..<colon.lowerBound].allSatisfy({ $0.isLetter || $0 == "_" }) {
            message = message[colon.upperBound...]
        }
        return message.isEmpty ? nil : "OpenCode: " + message
    }

    /// A conversation as one prompt: these tools take a single message, so earlier turns are
    /// written out as a transcript before the last message. System turns become the instructions.
    public static func prompt(from turns: [ChatTurn]) -> (system: String?, prompt: String) {
        let system = turns.filter { $0.role == .system }.compactMap(\.content).filter { !$0.isEmpty }
        let lines: [(role: Role, text: String)] = turns.compactMap { turn in
            switch turn.role {
            case .system: return nil
            case .tool: return (.user, "Tool result: \(turn.content ?? "")")
            case .assistant where !turn.toolCalls.isEmpty:
                let asked = "Asked to use " + turn.toolCalls.map { "\($0.name) \($0.arguments)" }.joined(separator: ", ") + "."
                return (.assistant, [turn.content ?? "", asked].filter { !$0.isEmpty }.joined(separator: "\n"))
            default:
                guard let text = turn.content, !text.isEmpty else { return nil }
                return (turn.role, text)
            }
        }
        let instructions = system.isEmpty ? nil : system.joined(separator: "\n\n")
        guard let last = lines.last else { return (instructions, "") }
        guard lines.count > 1 else { return (instructions, last.text) }
        func written(_ lines: some Sequence<(role: Role, text: String)>) -> String {
            lines.map { ($0.role == .assistant ? "You: " : "Them: ") + $0.text }.joined(separator: "\n\n")
        }
        // Mid-task: the last thing said is a tool's output, not a message to answer.
        if turns.last?.role == .tool {
            return (instructions, "The conversation so far:\n\n\(written(lines))\n\n---\n\nCarry on from the last tool result. Do not repeat steps that are already done.")
        }
        let transcript = written(lines.dropLast())
        return (instructions, "The conversation so far:\n\n\(transcript)\n\n---\n\nAnswer this, the latest message:\n\n\(last.text)")
    }
}

/// Finds the tools on this Mac and asks them their version. Apps started from the Dock see a
/// short PATH, so the usual install folders are searched by name.
public struct LocalBrainLocator: Sendable {
    public var folders: [URL]

    public init(folders: [URL]? = nil) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.folders = folders ?? [
            "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin",
        ].map { URL(fileURLWithPath: $0) } + [
            ".local/bin", ".claude/local", ".opencode/bin", ".bun/bin", ".npm-global/bin", ".volta/bin",
        ].map { home.appendingPathComponent($0) }
    }

    public func executable(for brain: LocalBrain) -> URL? {
        folders.map { $0.appendingPathComponent(brain.command) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// "2.1.309 (Claude Code)" → "2.1.309".
    public func version(of brain: LocalBrain) async -> String? {
        guard let url = executable(for: brain),
              let output = try? await LocalBrainRun.output(url, ["--version"], folders: folders)
        else { return nil }
        return Self.version(in: output)
    }

    static func version(in output: String) -> String? {
        output.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            .first { $0.first?.isNumber == true && $0.contains(".") }
    }

    /// The newest published version, from the npm registry. Read-only; nothing about the person
    /// is sent.
    public static func latestVersion(of brain: LocalBrain, fetch: @Sendable (URLRequest) async throws -> Data) async -> String? {
        guard !brain.package.isEmpty else { return nil } // Antigravity updates itself from its own installer.
        let name = brain.package.replacingOccurrences(of: "/", with: "%2F")
        guard let url = URL(string: "https://registry.npmjs.org/\(name)/latest"),
              let data = try? await fetch(URLRequest(url: url)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return object["version"] as? String
    }

    /// Runs the tool's own updater; returns its last line of output, for the person to read.
    public func update(_ brain: LocalBrain) async -> String {
        guard let url = executable(for: brain) else { return "\(brain.name) isn't installed." }
        let output = (try? await LocalBrainRun.output(url, brain.updateArguments, folders: folders)) ?? ""
        return output.split(separator: "\n").last.map { String($0).trimmingCharacters(in: .whitespaces) } ?? "Done."
    }

    /// Who is signed in to Antigravity CLI, if anyone. Newer CLIs have `login --status`; an
    /// older one rejects that word, so asking its model catalog is the fallback.
    public func geminiLoginStatus() async -> GeminiLoginStatus {
        guard let executable = executable(for: .gemini) else { return GeminiLoginStatus() }
        let probe = try? await LocalBrainRun.result(
            executable, ["login", "--status"], folders: folders,
            environment: LocalBrain.gemini.environment, directory: FileManager.default.temporaryDirectory
        )
        if let probe, probe.status == 0 {
            return GeminiLoginStatus(
                installed: true, signedIn: true, email: LocalBrain.geminiEmail(in: probe.text)
            )
        }
        if let probe, probe.status != 0, !probe.text.lowercased().contains("unexpected argument") {
            return GeminiLoginStatus(installed: true)
        }
        let provider = LocalBrainProvider(
            brain: .gemini, locator: self, directory: FileManager.default.temporaryDirectory
        )
        let listed = (try? await provider.models()) ?? []
        return GeminiLoginStatus(installed: true, signedIn: !listed.isEmpty)
    }

    /// Starts Antigravity CLI's own Google login in the browser. Returns what went wrong, or nil
    /// once it finished. Muster never receives or stores the OAuth tokens.
    public func signInToGemini() async -> String? {
        guard let executable = executable(for: .gemini) else {
            return "\(LocalBrain.gemini.name) needs the Antigravity CLI installed first."
        }
        do {
            let result = try await LocalBrainRun.result(
                executable, ["login"], folders: folders,
                environment: LocalBrain.gemini.environment, directory: FileManager.default.temporaryDirectory
            )
            guard result.status == 0 else {
                let last = result.text.split(separator: "\n")
                    .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                    .last(where: { !$0.isEmpty })
                if let last, last.localizedCaseInsensitiveContains("unexpected argument") {
                    return "Update Antigravity CLI before signing in from Muster, then try again."
                }
                return last.map { "Google sign-in did not finish: \($0)" } ?? "Google sign-in did not finish."
            }
            return nil
        } catch {
            return "Google sign-in did not start: \(error.localizedDescription)"
        }
    }

    public static func urlSession(_ request: URLRequest) async throws -> Data {
        try await URLSession.shared.data(for: request).0
    }

    /// True when `latest` is a higher dotted version than `installed`.
    public static func isNewer(_ latest: String, than installed: String) -> Bool {
        let a = latest.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        let b = installed.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        for index in 0..<max(a.count, b.count) {
            let left = index < a.count ? a[index] : 0, right = index < b.count ? b[index] : 0
            if left != right { return left > right }
        }
        return false
    }
}

/// A newer version of one of the person's own coding tools, worth a quiet notice.
public struct BrainUpdate: Identifiable, Equatable, Sendable {
    public let brain: LocalBrain
    public let installed: String
    public let latest: String
    public var id: String { brain.rawValue }

    public init(brain: LocalBrain, installed: String, latest: String) {
        self.brain = brain
        self.installed = installed
        self.latest = latest
    }

    /// Installed brains with a newer version out, leaving out a version the person dismissed:
    /// `dismissed` maps a brain's raw value to the version they closed the notice for.
    public static func pending(
        installed: [LocalBrain: String], latest: [LocalBrain: String], dismissed: [String: String]
    ) -> [BrainUpdate] {
        LocalBrain.enabledCases.compactMap { brain in
            guard let have = installed[brain], let newest = latest[brain],
                  LocalBrainLocator.isNewer(newest, than: have), dismissed[brain.rawValue] != newest
            else { return nil }
            return BrainUpdate(brain: brain, installed: have, latest: newest)
        }
    }
}

/// Running one of the tools as a child process.
enum LocalBrainRun {
    struct Result: Sendable {
        var text: String
        var status: Int32
    }

    static func environment(adding extra: [String: String], folders: [URL]) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let path = folders.map(\.path) + (environment["PATH"]?.split(separator: ":").map(String.init) ?? [])
        environment["PATH"] = path.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ":")
        environment.merge(extra) { $1 }
        return environment
    }

    /// Runs to the end and returns what it printed, standard output then standard error.
    static func output(
        _ executable: URL, _ arguments: [String], folders: [URL],
        environment extra: [String: String] = [:], directory: URL? = nil
    ) async throws -> String {
        try await result(
            executable, arguments, folders: folders, environment: extra, directory: directory
        ).text
    }

    /// The same run, also reporting its exit status.
    static func result(
        _ executable: URL, _ arguments: [String], folders: [URL],
        environment extra: [String: String] = [:], directory: URL? = nil
    ) async throws -> Result {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            process.environment = environment(adding: extra, folders: folders)
            process.currentDirectoryURL = directory
            let out = Pipe()
            process.standardOutput = out
            process.standardError = out
            process.standardInput = FileHandle.nullDevice
            // Read while the tool runs: one that prints more than a pipe holds would block forever
            // if nobody read until it exited. Answer after EOF, so nothing is cut.
            let collected = CapturedOutput()
            let reading = DispatchQueue(label: "app.muster.tool-output")
            reading.async {
                while true {
                    let data = out.fileHandleForReading.availableData
                    guard !data.isEmpty else { return }
                    collected.append(data)
                }
            }
            process.terminationHandler = { process in
                reading.async {
                    continuation.resume(returning: Result(text: collected.text, status: process.terminationStatus))
                }
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                try? out.fileHandleForWriting.close()
                continuation.resume(throwing: error)
            }
        }
    }
}

/// What a child process printed, collected by its one reader.
private final class CapturedOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ more: Data) {
        lock.withLock { data.append(more) }
    }

    var text: String {
        lock.withLock { String(decoding: data, as: UTF8.self) }
    }
}

public enum LocalBrainError: Error, LocalizedError, Equatable {
    case notInstalled(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case let .notInstalled(name): "\(name) isn't installed on this Mac. Install it, sign in once in Terminal, then try again."
        case let .failed(message): message
        }
    }
}

/// What Antigravity CLI says about its Google account, read for Settings. There is no Muster
/// token: the CLI owns the session, and this is only its answer.
public struct GeminiLoginStatus: Equatable, Sendable {
    public var installed: Bool
    public var signedIn: Bool
    public var email: String?

    public init(installed: Bool = false, signedIn: Bool = false, email: String? = nil) {
        self.installed = installed
        self.signedIn = signedIn
        self.email = email
    }
}

/// A teammate's brain that is one of the person's own tools. Each answer is one run of it.
public struct LocalBrainProvider: ChatProvider {
    public let brain: LocalBrain
    public let locator: LocalBrainLocator
    /// The folder the tool starts in: an empty one when it only chats, the project when it works.
    public let directory: URL
    /// How the turn runs: chatting only, or working with its own tools (ADR 0034).
    public let access: LocalBrain.Access
    /// Where pictures that go as files are written; the start folder unless given.
    public let attachmentsDirectory: URL?
    /// Optional local loopback MCP bridge giving `.ownTools` turns access to Muster's crew tools.
    public let mcpBridge: MCPBridgeEndpoint?
    /// Gemini plan's process across the tool rounds of one answer (ADR 0070).
    private let toolSession: GeminiToolSession?

    public init(
        brain: LocalBrain, locator: LocalBrainLocator = LocalBrainLocator(), directory: URL,
        access: LocalBrain.Access = .chat, attachmentsDirectory: URL? = nil,
        mcpBridge: MCPBridgeEndpoint? = nil
    ) {
        self.brain = brain
        self.locator = locator
        self.directory = directory
        self.access = access
        self.attachmentsDirectory = attachmentsDirectory
        self.mcpBridge = mcpBridge
        toolSession = brain.takesMusterTools && access == .chat
            ? GeminiToolSession(locator: locator, directory: directory) : nil
    }

    /// Lists exact versioned models from Claude Code's local catalog, Codex's local cache, or
    /// OpenCode's current free catalog.
    public func models() async throws -> [String] {
        switch brain {
        case .claudeCode:
            return LocalBrain.claudeCodeModels(home: FileManager.default.homeDirectoryForCurrentUser)
        case .codex:
            return LocalBrain.codexModels(home: FileManager.default.homeDirectoryForCurrentUser)
        case .openCode:
            guard let executable = locator.executable(for: brain) else {
                throw LocalBrainError.notInstalled(brain.name)
            }
            let output = try await LocalBrainRun.output(
                executable, ["models", "opencode", "--verbose"], folders: locator.folders,
                environment: brain.environment, directory: FileManager.default.temporaryDirectory
            )
            return LocalBrain.currentFreeOpenCodeModels(in: output)
        case .gemini:
            guard let executable = locator.executable(for: brain) else {
                throw LocalBrainError.notInstalled(brain.name)
            }
            let output = try await LocalBrainRun.output(
                executable, ["models"], folders: locator.folders,
                environment: brain.environment, directory: FileManager.default.temporaryDirectory
            )
            return LocalBrain.geminiModels(in: output)
        }
    }

    public func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        if let toolSession, !tools.isEmpty {
            return toolSession.stream(model: model, turns: turns, tools: tools)
        }
        return AsyncThrowingStream { continuation in
            guard let executable = locator.executable(for: brain) else {
                continuation.finish(throwing: LocalBrainError.notInstalled(brain.name))
                return
            }
            let (system, prompt) = LocalBrain.prompt(from: turns)
            let images = turns.flatMap(\.images)
            // OpenCode and Codex attach files by path; Claude Code takes them inline.
            var files: [URL] = []
            if brain == .openCode || brain == .codex {
                let folder = (attachmentsDirectory ?? directory).appendingPathComponent("pictures")
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                for image in images {
                    let file = folder.appendingPathComponent(UUID().uuidString + ".jpg")
                    if (try? image.data.write(to: file)) != nil { files.append(file) }
                }
            }
            // Claude Code takes MCP server definitions from an owner-only temp JSON file that is
            // removed as soon as the process exits.
            var claudeConfigFile: URL?
            if brain == .claudeCode, access == .ownTools, let mcpBridge {
                let payload: [String: Any] = [
                    "mcpServers": [
                        "muster": [
                            "type": "http",
                            "url": mcpBridge.url.absoluteString,
                            "headers": ["Authorization": "Bearer \(mcpBridge.token)"],
                        ],
                    ],
                ]
                if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.withoutEscapingSlashes]) {
                    let temp = FileManager.default.temporaryDirectory
                        .appendingPathComponent("muster-mcp-\(UUID().uuidString).json")
                    if FileManager.default.createFile(
                        atPath: temp.path, contents: data,
                        attributes: [.posixPermissions: 0o600]
                    ) {
                        claudeConfigFile = temp
                    }
                }
            }
            let process = Process()
            process.executableURL = executable
            process.arguments = brain.arguments(
                model: model, system: system, prompt: prompt,
                inlinePictures: brain == .claudeCode && !images.isEmpty, files: files, access: access,
                claudeMCPConfigPath: claudeConfigFile?.path, mcpBridge: mcpBridge
            )
            process.environment = LocalBrainRun.environment(
                adding: brain.environment(for: access, mcpBridge: mcpBridge), folders: locator.folders
            )
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            process.currentDirectoryURL = directory
            let out = Pipe(), err = Pipe(), input = Pipe()
            process.standardOutput = out
            process.standardError = err
            process.standardInput = brain.readsPromptFromStandardInput ? input : FileHandle.nullDevice

            let reader = LineReader(brain: brain, continuation: continuation)
            // One reader per pipe, each to EOF. Reading through a readability handler and draining
            // on exit raced: the handler could still be appending when the drain answered, losing
            // the tool's last line (sometimes its whole answer). The stream ends when both pipes
            // closed and the process exited, whichever happens last.
            let outputReading = DispatchQueue(label: "app.muster.localbrain-output")
            outputReading.async {
                while true {
                    let data = out.fileHandleForReading.availableData
                    guard !data.isEmpty else { break }
                    reader.take(data)
                }
                reader.outputEnded()
            }
            let logReading = DispatchQueue(label: "app.muster.localbrain-log")
            logReading.async {
                while true {
                    let data = err.fileHandleForReading.availableData
                    guard !data.isEmpty else { break }
                    reader.takeLog(data)
                }
                reader.logEnded()
            }
            let cleanupFile = claudeConfigFile
            process.terminationHandler = { process in
                if let cleanupFile { try? FileManager.default.removeItem(at: cleanupFile) }
                reader.processEnded(status: process.terminationStatus)
            }
            continuation.onTermination = { _ in
                if process.isRunning { process.terminate() }
                if let cleanupFile { try? FileManager.default.removeItem(at: cleanupFile) }
            }
            do {
                try process.run()
                if brain.readsPromptFromStandardInput {
                    // Write stdin off the caller's executor using throwing write so large prompts
                    // never block the MainActor and EPIPE never throws an uncaught NSException.
                    let payload = brain.standardInput(prompt: prompt, images: images)
                    DispatchQueue(label: "app.muster.localbrain-input").async {
                        try? input.fileHandleForWriting.write(contentsOf: payload)
                        try? input.fileHandleForWriting.close()
                    }
                }
            } catch {
                // Close the pipes so the readers stop instead of waiting for a tool that never ran.
                try? out.fileHandleForWriting.close()
                try? err.fileHandleForWriting.close()
                continuation.finish(throwing: LocalBrainError.failed("\(brain.name) could not start: \(error.localizedDescription)"))
            }
        }
    }
}

/// Splits the tool's output into lines as it arrives and turns them into stream events.
private final class LineReader: @unchecked Sendable {
    private let brain: LocalBrain
    private let continuation: AsyncThrowingStream<StreamEvent, Error>.Continuation
    private let lock = NSLock()
    private var buffer = Data()
    private var log = Data()
    private var logLineBuffer = Data()
    private var spoke = false
    private var done = false
    private var final: String?
    private var failure: String?
    private var outputClosed = false
    private var logClosed = false
    private var exitStatus: Int32?

    init(brain: LocalBrain, continuation: AsyncThrowingStream<StreamEvent, Error>.Continuation) {
        self.brain = brain
        self.continuation = continuation
    }

    func take(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...newline)
            handle(line)
        }
    }

    /// Standard error: kept for the last line, and read for a failure the tool will not report.
    func takeLog(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        log.append(data)
        guard !done else { return }
        logLineBuffer.append(data)
        while let newline = logLineBuffer.firstIndex(of: 0x0A) {
            let line = String(decoding: logLineBuffer[logLineBuffer.startIndex..<newline], as: UTF8.self)
            logLineBuffer.removeSubrange(logLineBuffer.startIndex...newline)
            if let message = brain.failure(inLog: line) {
                // Finishing ends the stream, which stops the process.
                done = true
                continuation.finish(throwing: LocalBrainError.failed(message))
                return
            }
        }
    }

    private func handle(_ line: String) {
        switch brain.parse(line) {
        case let .text(text):
            spoke = true
            continuation.yield(.text(text))
        case let .thinking(thought): continuation.yield(.thinking(thought))
        case let .tool(name, detail):
            continuation.yield(.localTool(name: name, detail: detail))
        case let .usage(used, resets, weekly, weeklyResets):
            continuation.yield(.planUsage(used: used, resetsAt: resets, weekly: weekly, weeklyResetsAt: weeklyResets))
        case let .final(text): final = text
        case let .failure(message): failure = message
        case .ignore: break
        }
    }

    /// Standard output reached EOF.
    func outputEnded() {
        lock.lock()
        defer { lock.unlock() }
        outputClosed = true
        finishIfComplete()
    }

    /// Standard error reached EOF.
    func logEnded() {
        lock.lock()
        defer { lock.unlock() }
        logClosed = true
        finishIfComplete()
    }

    /// The tool exited with `status`.
    func processEnded(status: Int32) {
        lock.lock()
        defer { lock.unlock() }
        exitStatus = status
        finishIfComplete()
    }

    /// Answers once the process exited and both pipes are closed. Called with the lock held.
    private func finishIfComplete() {
        guard !done, outputClosed, logClosed, let status = exitStatus else { return }
        done = true
        let stderr = String(decoding: log, as: UTF8.self)
        if !logLineBuffer.isEmpty {
            let trailing = String(decoding: logLineBuffer, as: UTF8.self)
            logLineBuffer.removeAll()
            if failure == nil, let message = brain.failure(inLog: trailing) {
                failure = message
            }
        }
        if !buffer.isEmpty {
            handle(String(decoding: buffer, as: UTF8.self))
            buffer.removeAll()
        }
        if !spoke, let final, !final.isEmpty {
            spoke = true
            continuation.yield(.text(final))
        }
        if let failure {
            continuation.finish(throwing: LocalBrainError.failed(failure))
        } else if !spoke, status != 0 {
            let last = stderr.split(separator: "\n").last.map(String.init) ?? "exit status \(status)"
            continuation.finish(throwing: LocalBrainError.failed("\(brain.name): \(last)"))
        } else {
            continuation.finish()
        }
    }
}

/// How much of a plan's window is used, as its own tool last reported it.
public struct PlanUsage: Codable, Equatable, Sendable {
    public var used: Double
    public var resetsAt: Date?
    public var seenAt: Date
    /// The week's share, when the plan has a weekly limit too, and when that resets.
    public var weekly: Double?
    public var weeklyResetsAt: Date?

    public init(used: Double, resetsAt: Date?, seenAt: Date, weekly: Double? = nil, weeklyResetsAt: Date? = nil) {
        self.used = used
        self.resetsAt = resetsAt
        self.seenAt = seenAt
        self.weekly = weekly
        self.weeklyResetsAt = weeklyResetsAt
    }
}
