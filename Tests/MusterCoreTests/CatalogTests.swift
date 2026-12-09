import Foundation
@testable import MusterCore
import Testing

/// Deferred tools: named in the prompt, loaded with tool_search, sent whole after (ADR 0040).
@MainActor
@Suite("Deferred tools", .serialized)
struct CatalogTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    func model(_ provider: ScriptedProvider, in folder: URL? = nil) -> AppModel {
        AppModel.offline(
            store: StateStore(fileURL: (folder ?? directory).appendingPathComponent("state.json")),
            secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider }
        )
    }

    @Test func deferredToolsAreAdvertisedBySummaryNotSchema() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([[.text("ok")]])
        let model = model(provider)
        let agent = try #require(model.agents.first)
        model.send("hi", to: agent.id)
        await model.waitForReply(agent.id)
        let request = try #require(provider.received.first)
        let names = request.tools.map(\.name)
        #expect(!names.contains("show_table") && !names.contains("voice_note"))
        #expect(names.contains("tool_search"))
        let instructions = try #require(request.turns.first?.content)
        #expect(instructions.contains("- show_table: "))
        #expect(instructions.contains("- voice_note: "))
    }

    @Test func toolSearchSelectsByName() {
        let tools = AppModel.dataTools.map(DeferredTool.init) + AppModel.voiceTools.map(DeferredTool.init)
        let (found, missing) = ToolCatalog.search("select:show_chart, voice_note,nope", among: tools)
        #expect(found.map(\.name) == ["show_chart", "voice_note"])
        #expect(missing == ["nope"])
        let (byWords, _) = ToolCatalog.search("show a chart", among: tools)
        #expect(byWords.first?.name == "show_chart")
        #expect(ToolCatalog.search("zzz", among: tools).found.isEmpty)
    }

    @Test func toolSearchLoadsTheFullSchema() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("tool_search", #"{"query":"select:show_table"}"#)],
            [.text("Loaded.")],
        ])
        let model = model(provider)
        let agent = try #require(model.agents.first)
        model.send("show me the invoices", to: agent.id)
        await model.waitForReply(agent.id)
        let result = try #require(provider.received[1].turns.last?.content)
        #expect(result.contains("show_table: "))
        #expect(result.contains("Arguments: {"))
        // From the next step on it is sent whole, exactly as it would be without deferring.
        let sent = try #require(provider.received[1].tools.first { $0.name == "show_table" })
        #expect(sent == AppModel.dataTools.first { $0.name == "show_table" })
        #expect(provider.received[1].turns.first?.content?.contains("- show_table: ") == false)
    }

    @Test func aCallToAnUnloadedDeferredToolExplainsItself() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("show_table", #"{"title":"Invoices","columns":["A"],"rows":[["1"]]}"#)],
            [.text("I'll load it.")],
        ])
        let model = model(provider)
        let agent = try #require(model.agents.first)
        model.send("show me", to: agent.id)
        await model.waitForReply(agent.id)
        #expect(provider.received.last?.turns.last?.content == "Error: `show_table` is deferred. Call tool_search with select:show_table first.")
        // Nothing ran: no table in the chat.
        #expect(!model.messages(for: agent.id).contains { $0.table != nil })
    }

    @Test func loadedToolsStayForTheConversationAndClearWithIt() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("tool_search", #"{"query":"select:voice_note"}"#)],
            [.text("Ready.")],
            [.text("Still here.")],
            [.text("Fresh.")],
        ])
        let model = model(provider)
        let agent = try #require(model.agents.first)
        model.send("load it", to: agent.id)
        await model.waitForReply(agent.id)
        model.send("again", to: agent.id)
        await model.waitForReply(agent.id)
        #expect(provider.received[2].tools.contains { $0.name == "voice_note" })

        model.clearConversation(agent.id)
        model.send("new start", to: agent.id)
        await model.waitForReply(agent.id)
        #expect(!(provider.received.last?.tools.contains { $0.name == "voice_note" } ?? true))
    }

    @Test func theToolBlockShrinksForARepresentativeTeammate() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        // A project teammate with the crew's computer use on, measured both ways.
        func toolTokens(everyTool: Bool, folder: String) async throws -> Int {
            let provider = ScriptedProvider([[.text("ok")]])
            let model = model(provider, in: directory.appendingPathComponent(folder))
            model.offersEveryTool = everyTool
            model.setComputerUse(true)
            let agent = try #require(model.agents.first)
            let project = directory.appendingPathComponent("\(folder)-project")
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            model.setProject(project, for: agent.id)
            model.send("hi", to: agent.id)
            await model.waitForReply(agent.id)
            let request = try #require(provider.received.first)
            return PromptMakeup.measure(turns: [], tools: request.tools).tools
        }
        let whole = try await toolTokens(everyTool: true, folder: "whole")
        let deferred = try await toolTokens(everyTool: false, folder: "deferred")
        #expect(Double(deferred) <= Double(whole) * 0.75, "tool block \(whole) → \(deferred) tokens")
    }
}
