import Foundation
@testable import MusterCore
import Testing

/// Gemini plan through the Antigravity CLI signed in on this Mac, with a pretend connector. Off
/// unless asked for, because it spends the person's plan:
/// MUSTER_LIVE_GEMINI=1 ./scripts/test.sh --filter GeminiLiveTests
@Suite("Gemini plan, live", .enabled(if: ProcessInfo.processInfo.environment["MUSTER_LIVE_GEMINI"] != nil))
@MainActor
struct GeminiLiveTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private func crew(_ github: FakeMCPClient) throws -> (model: AppModel, agent: Agent, project: URL) {
        let project = directory.appendingPathComponent("site")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try "The launch color is vermilion-42.\n".write(to: project.appendingPathComponent("NOTES.md"), atomically: true, encoding: .utf8)
        var state = AppState.initial()
        if !state.providers.contains(where: { $0.id == LocalBrain.gemini.providerID }) {
            state.providers.append(LocalBrain.gemini.preset())
        }
        let connector = Connector(name: "GitHub", transport: .stdio(command: "true", arguments: []))
        state.connectors = [connector]
        state.agents[0].providerID = LocalBrain.gemini.providerID
        state.agents[0].model = ProcessInfo.processInfo.environment["MUSTER_LIVE_MODEL"] ?? ""
        state.agents[0].project = project.path
        state.agents[0].connectors = [AgentConnector(connectorID: connector.id, allowsReadOnly: false)]
        let store = StateStore(fileURL: directory.appendingPathComponent("state.json"))
        try store.save(state)
        let runs = directory.appendingPathComponent("runs")
        let model = AppModel.offline(
            store: store, secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in LocalBrainProvider(brain: .gemini, directory: runs) },
            makeConnectorClient: { _, _ in github }
        )
        return (model, try #require(model.agents.first), project)
    }

    private func github() -> FakeMCPClient {
        FakeMCPClient(
            tools: [MCPTool(
                name: "list_issues", summary: "List a repository's open issues.",
                inputSchema: .object([
                    "type": .string("object"),
                    "properties": .object(["repo": .object(["type": .string("string")])]),
                    "required": .array([.string("repo")]),
                ])
            )],
            result: MCPToolResult(text: "#71 Checkout button overlaps the footer")
        )
    }

    /// Says yes to every card until `done`, and answers how many it approved.
    private func approving(_ model: AppModel, _ agent: Agent, until done: () -> Bool) async -> Int {
        var approved = 0
        for _ in 0..<900 where !done() {
            if let card = model.messages(for: agent.id).last(where: { $0.activity?.status == .waiting }) {
                model.resolveApproval(card.id, approve: true)
                approved += 1
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return approved
    }

    @Test func readsTheRoomsFolder() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, agent, project) = try crew(github())
        let room = model.addRoom(name: "Office", memberIDs: [agent.id])
        model.setRoomProject(project, for: room.id)
        model.post("What is the launch color in NOTES.md?", to: room.id)
        await model.waitForRoom(room.id)
        let said = model.room(room.id)?.messages.filter { $0.role == .assistant }.map(\.content).joined(separator: "\n") ?? ""
        #expect(said.contains("vermilion-42"), "\(said)")
    }

    @Test func usesAConnectorFromTheRoomAfterTheCard() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let github = github()
        let (model, agent, project) = try crew(github)
        let room = model.addRoom(name: "Office", memberIDs: [agent.id])
        model.setRoomProject(project, for: room.id)
        model.post("Use your GitHub connector to list the open issues of acme/site and post them here.", to: room.id)
        let inRoom = { model.room(room.id)?.messages.contains { $0.author == agent.id && $0.content.contains("71") } == true }
        let approved = await approving(model, agent, until: inRoom)
        let trail = model.messages(for: agent.id).map { "\($0.role): \($0.content) \($0.activity.map { "[\($0.subject) \($0.status)]" } ?? "")" }
        #expect(inRoom(), "\(trail)")
        #expect(approved >= 1)
        #expect(github.callRecords.first?.name == "list_issues")
    }
}
