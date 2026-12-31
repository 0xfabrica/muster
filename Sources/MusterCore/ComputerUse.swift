import Foundation
#if os(macOS)
import ApplicationServices
#endif

/// Reads and operates other apps on this Mac through their accessibility tree: lists open apps,
/// describes an app's window with a ref for each control, and clicks, types or presses keys,
/// each behind its own card (ADR 0023, 0024, 0058).
public protocol DesktopReader: Sendable {
    /// Which backend implements this reader.
    var backendKind: DesktopBackendKind { get }
    /// The capabilities this backend supports. Unsupported capabilities fail closed.
    var capabilities: DesktopCapabilities { get }
    /// Structured readiness, separating external CLI installation from Accessibility permission.
    func availability() -> DesktopAvailability
    /// Where the legacy command-line tool is, or nil when not installed or not required by this backend.
    func toolURL() -> URL?
    /// Whether macOS lets Muster (and so any helper it starts) read other apps.
    func isTrusted() -> Bool
    func openApps() async throws -> [String]
    /// The app's front window: an indented outline of roles and names, and the refs that name its controls.
    func look(at app: String) async throws -> DesktopWindow
    /// Carries out one step and returns what the tool reported.
    func act(_ action: DesktopAction) async throws -> String
}

public extension DesktopReader {
    var backendKind: DesktopBackendKind { .legacyCLI }
    var capabilities: DesktopCapabilities { [.listApps, .observeAX, .actAX] }
    func toolURL() -> URL? { nil }

    func availability() -> DesktopAvailability {
        if backendKind == .legacyCLI, toolURL() == nil {
            return .missingTool(
                name: "agent-desktop",
                message: DesktopError.notInstalled.localizedDescription
            )
        }
        guard isTrusted() else {
            return .missingAccessibilityPermission(message: DesktopError.notTrusted.localizedDescription)
        }
        return .ready(backend: backendKind, capabilities: capabilities)
    }
}

/// One look at an app's window. Refs are only good for the snapshot that made them.
public struct DesktopWindow: Equatable, Sendable {
    public var app: String
    public var snapshotID: String
    public var outline: String
    /// Short ref ("e8") → how the control reads ("button “Save”").
    public var controls: [String: String]

    public init(app: String, snapshotID: String, outline: String, controls: [String: String]) {
        self.app = app
        self.snapshotID = snapshotID
        self.outline = outline
        self.controls = controls
    }

    /// The tool's qualified ref for a short one.
    public func qualified(_ ref: String) -> String { "@\(snapshotID):\(ref)" }
}

/// One step in another app. Never physical input: the tool acts through accessibility, so the
/// pointer does not move and the person's typing is not interrupted.
public enum DesktopAction: Equatable, Sendable {
    case click(ref: String)
    case type(ref: String, text: String)
    case press(app: String, keys: String)

    var arguments: [String] {
        switch self {
        case let .click(ref): ["click", ref]
        case let .type(ref, text): ["type", ref, text]
        case let .press(app, keys): ["press", keys, "--app", app]
        }
    }

    /// Keys like `return`, `cmd+s` or `ctrl+shift+z`: names and modifiers joined with `+`.
    public static func isKeys(_ keys: String) -> Bool {
        let parts = keys.split(separator: "+", omittingEmptySubsequences: false)
        return !keys.isEmpty && keys.count <= 40 && parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy { $0.isLetter || $0.isNumber }
        }
    }
}

public enum DesktopError: LocalizedError, Equatable {
    case notInstalled
    case notTrusted
    case unsupportedCapability(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .notInstalled: "agent-desktop is not installed. Install it in Settings ▸ Mac apps ▸ Other apps."
        case .notTrusted: "Muster is not allowed to read other apps. Turn it on in System Settings ▸ Privacy & Security ▸ Accessibility."
        case let .unsupportedCapability(capability): "This Other apps backend does not support \(capability)."
        case let .failed(message): message
        }
    }
}

/// The `agent-desktop` command-line tool (Vercel Labs, Apache-2.0): fetched by Muster when the
/// person asks (see `DesktopInstaller`), or installed by them with npm.
public struct AgentDesktop: DesktopReader {
    public init() {}

    /// An app opened from the Finder has a short PATH, so the usual install places are tried too.
    public func toolURL() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var folders = [DesktopInstaller.folder.path]
        folders += (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        folders += [
            "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.npm-global/bin", "\(home)/.bun/bin",
            "\(home)/.volta/bin", "\(home)/Library/pnpm", "\(home)/.local/bin",
        ]
        for folder in folders {
            let path = (folder as NSString).appendingPathComponent("agent-desktop")
            if FileManager.default.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        }
        return nil
    }

    #if os(macOS)
    public func isTrusted() -> Bool { AXIsProcessTrusted() }
    #else
    public func isTrusted() -> Bool { false }
    #endif

    public func openApps() async throws -> [String] {
        try DesktopOutput.apps(from: await run(["list-apps"]))
    }

    public func look(at app: String) async throws -> DesktopWindow {
        try DesktopOutput.window(app, from: await run(["snapshot", "--app", app, "-i"]))
    }

    public func act(_ action: DesktopAction) async throws -> String {
        try DesktopOutput.result(from: await run(action.arguments))
    }

    /// Runs the tool and returns what it printed. It prints one JSON envelope per command.
    private func run(_ arguments: [String]) async throws -> Data {
        guard let tool = toolURL() else { throw DesktopError.notInstalled }
        guard isTrusted() else { throw DesktopError.notTrusted }
        return try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = tool
            process.arguments = arguments
            var environment = ProcessInfo.processInfo.environment
            // npm installs it as a node script; node must be findable from a Finder launch too.
            environment["PATH"] = [tool.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
                .joined(separator: ":")
            process.environment = environment
            let output = Pipe()
            process.standardOutput = output
            process.standardError = Pipe()
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: DesktopError.failed("Could not start agent-desktop: \(error.localizedDescription)"))
                return
            }
            // A tool that hangs is stopped; stopping one that already finished does nothing.
            DispatchQueue.global().asyncAfter(deadline: .now() + 30) { if process.isRunning { process.terminate() } }
            // Read while it runs: a big window fills the pipe before the tool can exit.
            DispatchQueue.global().async {
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                continuation.resume(returning: data)
            }
        }
    }
}

/// Turns the tool's JSON into the few lines a model needs.
public enum DesktopOutput {
    /// How much of an outline a teammate reads. A busy window runs to thousands of controls.
    public static let limit = 12_000

    static func envelope(_ data: Data) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw DesktopError.failed(text.isEmpty ? "agent-desktop printed nothing." : "agent-desktop said: \(text.prefix(300))")
        }
        if object["ok"] as? Bool == false {
            let error = object["error"] as? [String: Any]
            let message = error?["message"] as? String ?? error?["code"] as? String ?? "agent-desktop failed."
            let suggestion = (error?["suggestion"] as? String).map { " \($0)" } ?? ""
            throw DesktopError.failed(message + suggestion)
        }
        return object
    }

    public static func apps(from data: Data) throws -> [String] {
        let data = try envelope(data)["data"]
        // Either a list of apps, or an object holding one.
        let list = (data as? [Any]) ?? ((data as? [String: Any])?["apps"] as? [Any]) ?? []
        let names = list.compactMap { item -> String? in
            if let name = item as? String { return name }
            return (item as? [String: Any])?["name"] as? String
        }
        return Array(Set(names)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// What a step did, in a line. The tool cannot always confirm an effect, and says so.
    public static func result(from data: Data) throws -> String {
        let object = try envelope(data)
        let delivery = (object["disposition"] as? [String: Any])?["delivery"] as? String
            ?? ((object["data"] as? [String: Any])?["disposition"] as? [String: Any])?["delivery"] as? String
        return delivery == "delivered_verified" || delivery == nil
            ? "Done."
            : "Sent, but the app did not confirm it. Look again before the next step."
    }

    public static func window(_ app: String, from data: Data) throws -> DesktopWindow {
        let body = try envelope(data)["data"] as? [String: Any] ?? [:]
        guard let tree = body["tree"] as? [String: Any] else { throw DesktopError.failed("agent-desktop returned no window.") }
        let snapshot = body["snapshot_id"] as? String ?? ""
        var lines: [String] = []
        var controls: [String: String] = [:]
        var length = 0
        var cut = false
        func walk(_ node: [String: Any], depth: Int) {
            guard !cut else { return }
            let role = (node["role"] as? String) ?? "element"
            let name = (node["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let value = (node["value"] as? String).map { String($0.prefix(120)) } ?? ""
            let children = node["children"] as? [[String: Any]] ?? []
            // Unnamed groups only add depth; their children carry the meaning.
            let says = depth == 0 || !name.isEmpty || !value.isEmpty
            var next = depth
            // "@s8f3k2p9:e8" → "e8": the snapshot is Muster's to remember, not the model's.
            let ref = (node["ref_id"] as? String)?.split(separator: ":").last.map(String.init)
            let truncationNote = "… (the window has more; this is the first part)"
            let contentLimit = max(1, limit - truncationNote.count - 1)
            if says || ref != nil {
                var line = String(repeating: "  ", count: depth) + role
                if !name.isEmpty { line += " “\(name)”" }
                if !value.isEmpty { line += " = \(value)" }
                if let ref {
                    controls[ref] = name.isEmpty ? role : "\(role) “\(name)”"
                    line += " [\(ref)]"
                }
                if length + line.count + 1 > contentLimit {
                    cut = true
                    return
                }
                lines.append(line)
                length += line.count + 1
                next += 1
            }
            for child in children { walk(child, depth: next) }
        }
        walk(tree, depth: 0)
        if cut { lines.append("… (the window has more; this is the first part)") }
        return DesktopWindow(app: app, snapshotID: snapshot, outline: lines.joined(separator: "\n"), controls: controls)
    }
}
