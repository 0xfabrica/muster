import Foundation
import MusterCore
import Testing

/// Where the time goes in a real answer, on a copy of the person's own state and keys.
/// Only with MUSTER_LIVE_STATE=1; prints the phases instead of asserting them.
@MainActor
@Suite("Live latency", .enabled(if: ProcessInfo.processInfo.environment["MUSTER_LIVE_STATE"] == "1"))
struct LiveLatencyTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    /// Reads one Keychain item through the `security` tool, never printing it.
    static func keychain(_ account: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", "app.muster.Muster", "-a", account, "-w"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
        let value = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    func model() throws -> AppModel {
        let source = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Muster/state.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: directory.appendingPathComponent("state.json"))
        let store = StateStore(fileURL: directory.appendingPathComponent("state.json"))
        let state = try #require(try store.load())
        let secrets = MemorySecrets()
        for provider in state.providers { secrets.values[provider.id.uuidString] = Self.keychain(provider.id.uuidString) }
        for connector in state.connectors {
            for field in connector.fields {
                let key = Connector.secretKey(connectorID: connector.id, field: field)
                secrets.values[key] = Self.keychain(key)
            }
        }
        // The one model that goes out on purpose: it measures the real brains and connectors.
        return AppModel(store: store, secrets: secrets)
    }

    @Test func aChatAnswer() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try model()
        let agent = try #require(model.agents.first)
        let start = Date()
        var line: Double?, first: Double?, thought: Double?
        model.send("Say hello in five words.", to: agent.id)
        while model.isStreaming(agent.id) || first == nil {
            if thought == nil, !model.thinking.isEmpty { thought = Date().timeIntervalSince(start) }
            let replies = model.messages(for: agent.id).filter { $0.role == .assistant && $0.createdAt >= start.addingTimeInterval(-1) }
            if line == nil, !replies.isEmpty { line = Date().timeIntervalSince(start) }
            if first == nil, replies.contains(where: { !$0.content.isEmpty }) { first = Date().timeIntervalSince(start) }
            if Date().timeIntervalSince(start) > 90 || (!model.isStreaming(agent.id) && line != nil) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        await model.waitForReply(agent.id)
        print("CHAT thinking shown at \(thought.map { String(format: "%.2f", $0) } ?? "-")s")
        print("CHAT \(agent.name): line \(line.map { String(format: "%.2f", $0) } ?? "-")s, first words \(first.map { String(format: "%.2f", $0) } ?? "-")s, done \(String(format: "%.2f", Date().timeIntervalSince(start)))s")
        print("CHAT reply: \(model.messages(for: agent.id).last?.content.prefix(120) ?? "")")
    }

    @Test func aRoomAnswer() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try model()
        let room = try #require(model.rooms.first)
        let before = room.messages.count
        let start = Date()
        var line: Double?, first: Double?
        model.post(ProcessInfo.processInfo.environment["MUSTER_LIVE_SAY"] ?? "Say hello in five words.", to: room.id)
        while Date().timeIntervalSince(start) < 120 {
            let replies = (model.room(room.id)?.messages ?? []).dropFirst(before + 1)
            if line == nil, !replies.isEmpty { line = Date().timeIntervalSince(start) }
            if first == nil, replies.contains(where: { !$0.content.isEmpty }) { first = Date().timeIntervalSince(start) }
            if !model.isBusy(room: room.id), line != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        for message in (model.room(room.id)?.messages ?? []).dropFirst(before + 1) {
            print("ROOM SAYS \(model.agent(message.author ?? UUID())?.name ?? "?"): \(message.content)")
        }
        print("ROOM \(room.name): line \(line.map { String(format: "%.2f", $0) } ?? "-")s, first words \(first.map { String(format: "%.2f", $0) } ?? "-")s, done \(String(format: "%.2f", Date().timeIntervalSince(start)))s")
    }

    /// The person's own first question, round by round: when each message appeared, how long
    /// the model reasoned, and how fast its words came. Commands are denied; the project is MUSTER_LIVE_PROJECT, a copy, or none.
    @Test func aRealQuestionRoundByRound() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try model()
        let agent = try #require(model.agents.first)
        var changed = agent
        changed.project = ProcessInfo.processInfo.environment["MUSTER_LIVE_PROJECT"]
        model.updateAgent(changed)
        model.clearConversation(agent.id)
        let start = Date()
        var seen: [UUID: (at: Double, kind: String)] = [:]
        var lengths: [UUID: Int] = [:]
        var thinkingFrom: [UUID: Double] = [:]
        var log: [String] = []
        model.send("What can you do for me?", to: agent.id)
        while Date().timeIntervalSince(start) < 180 {
            let now = Date().timeIntervalSince(start)
            for (id, since) in model.thinking where thinkingFrom[id] == nil { thinkingFrom[id] = since.timeIntervalSince(start) }
            for message in model.messages(for: agent.id) where message.role == .assistant {
                let kind = message.activity.map { "activity \($0.kind)" } ?? message.choice.map { _ in "choice" } ?? "text"
                if seen[message.id] == nil {
                    seen[message.id] = (now, kind)
                    log.append(String(format: "%6.2fs  new %@", now, kind))
                }
                if message.activity?.status == .waiting { model.resolveApproval(message.id, approve: false) }
                let count = message.content.count
                if count != lengths[message.id, default: 0] {
                    if lengths[message.id, default: 0] == 0 { log.append(String(format: "%6.2fs  first words (thinking began %@)", now, thinkingFrom[message.id].map { String(format: "%.2fs", $0) } ?? "never")) }
                    lengths[message.id] = count
                }
            }
            if !model.isStreaming(agent.id), Date().timeIntervalSince(start) > 1 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        log.append(String(format: "%6.2fs  done, %d messages", Date().timeIntervalSince(start), model.messages(for: agent.id).count))
        print("ROUNDS\n" + log.joined(separator: "\n"))
    }
}
