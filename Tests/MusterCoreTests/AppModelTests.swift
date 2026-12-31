import Foundation
@testable import MusterCore
import Testing
#if os(macOS)
import CoreGraphics
import ImageIO
#endif

/// Plays back one scripted reply per model call, or fails, and records what it was asked.
final class ScriptedProvider: ChatProvider, @unchecked Sendable {
    private var rounds: [[StreamEvent]]
    let failure: Error?
    private(set) var received: [(model: String, turns: [ChatTurn], tools: [ToolSpec])] = []

    init(_ rounds: [[StreamEvent]] = [], failure: Error? = nil) {
        self.rounds = rounds
        self.failure = failure
    }

    convenience init(text: String...) {
        self.init([text.map(StreamEvent.text)])
    }

    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        received.append((model, turns, tools))
        let events = rounds.isEmpty ? [] : rounds.removeFirst()
        let failure = failure
        return AsyncThrowingStream { continuation in
            for event in events { continuation.yield(event) }
            continuation.finish(throwing: failure)
        }
    }
}

/// Answers only when the test releases it, to show what happens while a teammate is still working.
final class GatedProvider: ChatProvider, @unchecked Sendable {
    let answer: String
    private let lock = NSLock()
    private var waiting: AsyncThrowingStream<StreamEvent, Error>.Continuation?

    init(answer: String) { self.answer = answer }

    var isWaiting: Bool { lock.withLock { waiting != nil } }

    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in self.lock.withLock { self.waiting = continuation } }
    }

    func release() {
        let continuation = lock.withLock { () -> AsyncThrowingStream<StreamEvent, Error>.Continuation? in
            defer { waiting = nil }
            return waiting
        }
        continuation?.yield(.text(answer))
        continuation?.finish()
    }
}

final class MemorySecrets: SecretStore, @unchecked Sendable {
    var values: [String: String] = [:]
    /// Answers every lookup with a key, as if all providers were set up.
    var fallback: String?
    /// Tests have no password dialog to wait for.
    var answersAtOnce: Bool { true }
    static var keyed: MemorySecrets {
        let secrets = MemorySecrets()
        secrets.fallback = "sk-test"
        return secrets
    }
    func secret(for key: String) -> String? { values[key] ?? fallback }
    func setSecret(_ value: String?, for key: String) throws { values[key] = value }
}

func ask(_ teammate: String, _ message: String, id: String = "call_1") -> StreamEvent {
    .toolCall(ToolCall(
        id: id, name: "ask_teammate",
        arguments: #"{"teammate":"\#(teammate)","message":"\#(message)"}"#
    ))
}

@MainActor
@Suite("App model")
struct AppModelTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    /// A model over the demo crew, each provider (by name) answered by its own script.
    func crew(_ scripts: [String: ScriptedProvider]) throws -> AppModel {
        try store.save(AppState.demo())
        return AppModel.offline(store: store, secrets: MemorySecrets.keyed) { config, _ in
            scripts[config.name] ?? ScriptedProvider(text: "ok")
        }
    }

    @Test func selectedBrainIsPersistedAndReceivesTheNextRequest() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let openAI = ScriptedProvider(text: "Ready")
        let model = try crew(["OpenAI": openAI])
        let agent = try #require(model.agents.first)
        let provider = try #require(model.providers.first { $0.name == "OpenAI" })
        let name = "gpt-5.4-mini-2026-03-17"
        var edited = agent
        edited.role = "Recently edited"
        model.updateAgent(edited)
        model.selectBrain(for: agent.id, providerID: provider.id, model: name)
        model.flushSave()
        let saved = try #require(try store.load()?.agents.first { $0.id == agent.id })
        #expect(saved.providerID == provider.id)
        #expect(saved.model == name)
        #expect(saved.role == edited.role)
        model.send("Hello", to: agent.id)
        await model.waitForReply(agent.id)
        #expect(openAI.received.map(\.model) == [name])
    }

    @Test func selectBrainTogglesClaudeCodeFullAccessOnEnterAndExit() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = AppState.initial()
        if !state.providers.contains(where: { $0.id == LocalBrain.claudeCode.providerID }) {
            state.providers.append(LocalBrain.claudeCode.preset())
        }
        try store.save(state)
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        let agent = try #require(model.agents.first)
        let openAI = try #require(model.providers.first { $0.name == "OpenAI" })

        #expect(!agent.fullAccess)
        model.selectBrain(for: agent.id, providerID: LocalBrain.claudeCode.providerID, model: "claude-opus-5-6")
        let onClaude = try #require(model.agent(agent.id))
        #expect(onClaude.providerID == LocalBrain.claudeCode.providerID)
        #expect(onClaude.model == "claude-opus-5-6")
        #expect(onClaude.fullAccess)
        #expect(onClaude.trustsWeb)

        model.selectBrain(for: agent.id, providerID: openAI.id, model: "gpt-6.3-astra")
        let backOnAPI = try #require(model.agent(agent.id))
        #expect(backOnAPI.providerID == openAI.id)
        #expect(backOnAPI.model == "gpt-6.3-astra")
        #expect(!backOnAPI.fullAccess)
        #expect(!backOnAPI.trustsWeb)
    }

    @Test func sendStreamsTheReplyAndPersistsIt() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider(text: "Hola", ", ", "equipo")
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in provider }
        let agent = try #require(model.agents.first)

        model.send("  hola  ", to: agent.id)
        #expect(model.isStreaming(agent.id))
        await model.waitForReply(agent.id)

        #expect(!model.isStreaming(agent.id))
        #expect(model.messages(for: agent.id).map(\.content) == ["hola", "Hola, equipo"])
        #expect(provider.received.first?.model == agent.model)
        #expect(provider.received.first?.turns.first?.role == .system)
        #expect(provider.received.first?.turns.last == ChatTurn(role: .user, content: "hola"))
        // Alone in the crew: workspace tools, but nobody to hand work to.
        #expect(provider.received.first?.tools.contains { $0.name == "ask_teammate" } == false)
        model.flushSave()
        #expect(try store.load()?.conversation(for: agent.id).messages.count == 2)
    }

    @Test func openAIModelsAreListedBeforeTheAccountAnswers() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        let openAI = try #require(model.providers.first { $0.name == "OpenAI" })
        #expect(model.modelChoices(for: openAI.id).contains("gpt-6-luna"))
        #expect(model.modelChoices(for: openAI.id).contains("gpt-5-mini"))
        #expect(model.modelChoices(for: ChatGPTPlan.providerID).contains(ChatGPTPlan.latestModel))
    }

    @Test func toolCallsWrittenAsTextNeverReachTheChat() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.initial())
        let provider = ScriptedProvider(text: "Lo miro.\n<invoke name=\"read_file\"><parameter name=\"path\">a.md</parameter></invoke>")
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in provider }
        let agent = try #require(model.agents.first)

        model.send("revisa esto", to: agent.id)
        await model.waitForReply(agent.id)

        #expect(model.messages(for: agent.id).last?.content == "Lo miro.")
    }

    @Test func aClaudeCodeTeammateWorksInItsProjectInFullAccess() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var state = AppState.initial()
        if !state.providers.contains(where: { $0.id == LocalBrain.claudeCode.providerID }) {
            state.providers.append(LocalBrain.claudeCode.preset())
        }
        state.agents[0].providerID = LocalBrain.claudeCode.providerID
        state.agents[0].model = LocalBrain.claudeCode.preset().defaultModel
        let project = directory.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        state.agents[0].project = project.path
        // Choosing the brain turns full access on; the person never had to.
        state.agents[0].fullAccess = false
        try store.save(state)
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        let agent = try #require(model.agents.first)

        #expect(agent.fullAccess)
        #expect(agent.trustsWeb)
        #expect(model.toolAccess(for: agent) == .own)
        let prompt = model.systemPrompt(for: agent, canHandOff: true, access: .own)
        #expect(prompt.contains("own tools"))
        #expect(prompt.contains("full access"))
        #expect(prompt.contains("project"))
        #expect(!prompt.contains("read_file"))
        #expect(!prompt.contains("This chat gives you no tools"))
    }

    @Test func choosingClaudeCodeForcesFullAccessAndLeavingDropsIt() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.initial())
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        var agent = try #require(model.agents.first)
        let api = try #require(model.providers.first)
        #expect(!agent.fullAccess)

        agent.providerID = LocalBrain.claudeCode.providerID
        agent.model = LocalBrain.claudeCode.preset().defaultModel
        model.updateAgent(agent)
        #expect(model.agents.first?.fullAccess == true)
        #expect(model.agents.first?.trustsWeb == true)

        var back = try #require(model.agents.first)
        back.providerID = api.id
        back.model = api.defaultModel
        model.updateAgent(back)
        #expect(model.agents.first?.fullAccess == false)
        #expect(model.agents.first?.trustsWeb == false)
    }

    @Test func aBrainWithoutToolsSaysSoInsteadOfWritingToolCalls() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        // The lead on OpenCode, one of the local brains Muster gives no tools (ADR 0034).
        var state = AppState.initial(localBrains: [.openCode])
        state.agents[0].model = "test/provider-model"
        try store.save(state)
        let provider = ScriptedProvider(text: """
        <invoke name="read_file">
        <parameter name="path">docs/specs/plan.md</parameter>
        </invoke>
        """)
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in provider }
        let agent = try #require(model.agents.first)

        model.send("revisa lo que proponen", to: agent.id)
        await model.waitForReply(agent.id)

        // The prompt no longer promises tools it cannot use.
        let system = try #require(provider.received.first?.turns.first?.content)
        #expect(system.contains("no tools"))
        #expect(!system.contains("read_file"))
        #expect(!system.contains("run_command"))
        #expect(!system.contains("update_plan"))
        // And a call written as text becomes a sentence, not markup in the bubble.
        let answer = try #require(model.messages(for: agent.id).last?.content)
        #expect(answer.contains("no tools in Muster"))
        #expect(!answer.contains("<invoke"))
    }

    @Test func leadHandsWorkToATeammateOnAnotherModel() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        // Lead runs on Anthropic, Fleet on OpenAI (see AppState.demo).
        let lead = ScriptedProvider([
            [.text("Checking with Fleet. "), ask("Fleet", "How many invoices are still bouncing?")],
            [.text("Fleet says 2 are still bouncing.")],
        ])
        let fleet = ScriptedProvider(text: "2 invoices, drafts ready.")
        let model = try crew(["Anthropic": lead, "OpenAI": fleet])
        let leadID = try #require(model.agents.first { $0.name == "Lead" }?.id)
        let fleetID = try #require(model.agents.first { $0.name == "Fleet" }?.id)
        let fleetBefore = model.messages(for: fleetID).count

        model.send("what's up with invoices?", to: leadID)
        await model.waitForReply(leadID)

        // Lead's side: its words, the handoff card with Fleet's answer, then its conclusion.
        let leadTail = model.messages(for: leadID).suffix(4)
        #expect(leadTail.map(\.content) == ["what's up with invoices?", "Checking with Fleet. ", "", "Fleet says 2 are still bouncing."])
        let card = try #require(leadTail.compactMap(\.handoff).first)
        #expect(card.teammateID == fleetID)
        #expect(card.request == "How many invoices are still bouncing?")
        #expect(card.reply == "2 invoices, drafts ready.")

        // Fleet's side: the message from Lead and its own answer, in its own conversation.
        let fleetNew = model.messages(for: fleetID).dropFirst(fleetBefore)
        #expect(fleetNew.map(\.content) == ["How many invoices are still bouncing?", "2 invoices, drafts ready."])
        #expect(fleetNew.first?.author == leadID)
        // The words as Lead wrote them, then the harness's request for an outcome line.
        let asked = fleet.received.first?.turns.last?.content ?? ""
        #expect(asked.hasPrefix("Lead, your teammate, writes: How many invoices are still bouncing?\n\n[Muster harness] End your answer"))

        // Lead's second call carries the tool call and Fleet's answer as its result.
        let second = try #require(lead.received.last?.turns)
        #expect(second.suffix(2).first?.toolCalls.first?.id == "call_1")
        #expect(second.last == ChatTurn(role: .tool, content: "2 invoices, drafts ready.", toolCallID: "call_1"))
        #expect(lead.received.first?.tools.contains { $0.name == "ask_teammate" } == true)
        #expect(!model.isStreaming(fleetID))
    }

    @Test func handoffsInOneStepRunTogetherAndReportInOrder() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.demo())
        // Lead asks Fleet and Markets in one step; Fleet holds its answer until the test lets go.
        let lead = ScriptedProvider([
            [ask("Fleet", "Invoices still bouncing?", id: "call_1"), ask("Markets", "How did the week close?", id: "call_2")],
            [.text("@Fleet: 2 bouncing.\n@Markets: up 1.8 %.")],
        ])
        let fleet = GatedProvider(answer: "2 invoices, drafts ready.")
        let markets = ScriptedProvider(text: "Up 1.8 %.")
        let providers: [String: any ChatProvider] = ["Anthropic": lead, "OpenAI": fleet, "DeepSeek": markets]
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { config, _ in
            providers[config.name] ?? ScriptedProvider(text: "ok")
        }
        let leadID = try #require(model.agents.first { $0.name == "Lead" }?.id)
        func card(_ name: String) -> Handoff? {
            let id = model.agents.first { $0.name == name }?.id
            return model.messages(for: leadID).compactMap(\.handoff).last { $0.teammateID == id }
        }

        model.send("how are we doing?", to: leadID)
        // Markets answers while Fleet is still working: the two run at the same time.
        await eventually { card("Markets")?.reply != nil && fleet.isWaiting }
        #expect(card("Markets")?.reply == "Up 1.8 %.")
        #expect(card("Fleet")?.reply == nil)

        fleet.release()
        await model.waitForReply(leadID)
        #expect(card("Fleet")?.reply == "2 invoices, drafts ready.")
        // The lead reads both answers in the order it asked.
        let results = try #require(lead.received.last?.turns.filter { $0.role == .tool })
        #expect(results.map(\.toolCallID) == ["call_1", "call_2"])
        #expect(results.map(\.content) == ["2 invoices, drafts ready.", "Up 1.8 %."])
    }

    @Test func handoffsStopAtTheDepthLimit() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        // Lead → Fleet → Markets; Markets is two deep and gets no tools.
        let lead = ScriptedProvider([[ask("Fleet", "ask markets")], [.text("done")]])
        let fleet = ScriptedProvider([[ask("Markets", "anything?")], [.text("markets said hi")]])
        let markets = ScriptedProvider(text: "hi")
        let model = try crew(["Anthropic": lead, "OpenAI": fleet, "DeepSeek": markets])
        let leadID = try #require(model.agents.first { $0.name == "Lead" }?.id)

        model.send("go", to: leadID)
        await model.waitForReply(leadID)

        func canHandOff(_ provider: ScriptedProvider) -> Bool {
            provider.received.first?.tools.contains { $0.name == "ask_teammate" } == true
        }
        #expect(canHandOff(lead))
        #expect(canHandOff(fleet))
        #expect(!canHandOff(markets))
        #expect(model.messages(for: leadID).last?.content == "done")
    }

    @Test func askingSomeoneWhoDoesNotExistExplainsWhoDoes() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let lead = ScriptedProvider([[ask("Payroll", "pay everyone")], [.text("Nobody does payroll.")]])
        let model = try crew(["Anthropic": lead])
        let leadID = try #require(model.agents.first { $0.name == "Lead" }?.id)
        let cardsBefore = model.messages(for: leadID).filter { $0.handoff != nil }.count

        model.send("run payroll", to: leadID)
        await model.waitForReply(leadID)

        let result = try #require(lead.received.last?.turns.last)
        #expect(result.role == .tool)
        #expect(result.content?.contains("Nobody called Payroll") == true)
        #expect(result.content?.contains("Fleet") == true)
        #expect(model.messages(for: leadID).filter { $0.handoff != nil }.count == cardsBefore)
    }

    @Test func failureBecomesAnErrorMessageThatIsNotSentAgain() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let failing = ScriptedProvider(failure: ProviderError.http(status: 401, body: "bad key"))
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in failing }
        let agent = try #require(model.agents.first)

        model.send("hola", to: agent.id)
        await model.waitForReply(agent.id)

        let last = try #require(model.messages(for: agent.id).last)
        #expect(last.isError)
        #expect(last.content.contains("refused the key"))
        #expect(model.state.conversation(for: agent.id).turns(instructions: "").compactMap(\.content) == ["hola"])
    }

    @Test func apiKeyIsPassedToTheProvider() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let seenKey = Locked<String?>(nil)
        let model = AppModel.offline(store: store, secrets: MemorySecrets()) { _, key in
            seenKey.value = key
            return ScriptedProvider(text: "ok")
        }
        let agent = try #require(model.agents.first)
        try model.setAPIKey("  sk-test \n", for: agent.providerID)

        model.send("hola", to: agent.id)
        await model.waitForReply(agent.id)
        #expect(seenKey.value == "sk-test")
    }

    @Test func aMissingKeyStopsBeforeCallingTheProvider() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider(text: "should not run")
        let model = AppModel.offline(store: store, secrets: MemorySecrets()) { _, _ in provider }
        let agent = try #require(model.agents.first)
        #expect(model.needsKey(agent))

        model.send("hola", to: agent.id)
        await model.waitForReply(agent.id)

        #expect(provider.received.isEmpty)
        let notice = try #require(model.messages(for: agent.id).last)
        #expect(notice.isError)
        #expect(notice.content.contains("Settings"))
    }

    @Test func checkConnectionReportsWhatWentWrong() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let working = AppModel.offline(store: store, secrets: MemorySecrets()) { _, _ in ScriptedProvider(text: "OK") }
        #expect(await working.checkConnection(try #require(working.providers.first?.id)) == nil)

        let broken = AppModel.offline(store: store, secrets: MemorySecrets()) { _, _ in
            ScriptedProvider(failure: ProviderError.http(status: 401, body: "invalid key"))
        }
        #expect(await broken.checkConnection(try #require(broken.providers.first?.id))?.contains("401") == true)
    }

    @Test func userNameFallsBackToTheMac() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel.offline(store: store, secrets: MemorySecrets())
        #expect(model.userName == NSFullUserName())
        model.setUserName("  Leo ")
        #expect(model.userName == "Leo")
        model.flushSave()
        #expect(try store.load()?.userName == "Leo")
    }

    @Test func everyTeammateReadsWhatThePersonSaysAboutThemselves() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider(text: "ok")
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in provider }
        let lead = try #require(model.agents.first)
        model.setUserName("Leo")
        model.setUserAbout("  Runs a tour company in London.\n")
        #expect(model.userAbout == "Runs a tour company in London.")
        model.flushSave()
        #expect(try store.load()?.userAbout == "Runs a tour company in London.")

        model.send("hola", to: lead.id)
        await model.waitForReply(lead.id)
        let system = provider.received.first?.turns.first?.content ?? ""
        #expect(system.contains("About Leo: Runs a tour company in London."))

        model.setUserAbout("   ")
        model.flushSave()
        #expect(try store.load()?.userAbout == nil)
    }

    @Test func deletingAnAgentDropsItsConversation() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in ScriptedProvider(text: "ok") }
        let first = try #require(model.agents.first)
        let second = model.addAgent()
        #expect(model.selectedAgentID == second.id)

        model.send("hola", to: second.id)
        await model.waitForReply(second.id)
        model.deleteAgent(second.id)

        #expect(model.agents.map(\.id) == [first.id])
        #expect(model.selectedAgentID == first.id)
        #expect(model.state.conversations.allSatisfy { $0.agentID != second.id })
    }

    @Test func unreadableStateIsNeverOverwritten() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: store.fileURL)

        let model = AppModel.offline(store: store, secrets: MemorySecrets())
        #expect(model.loadError != nil)
        model.addAgent()
        #expect(try String(contentsOf: store.fileURL, encoding: .utf8) == "not json")
    }
}

final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

#if os(macOS)
@MainActor
@Suite("Profile photo")
struct ProfilePhotoTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    /// A plain square PNG of the given side, written where the person might keep a photo.
    func picture(side: Int) throws -> URL {
        let url = directory.appendingPathComponent("Pictures/me.png")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = try #require(CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.3, green: 0.6, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    @Test func aPhotoIsShrunkKeptBesideTheStateAndCanBeRemoved() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel.offline(store: store, secrets: MemorySecrets())
        #expect(model.userPhotoURL == nil)

        try model.setUserPhoto(from: try picture(side: 2000))
        let saved = try #require(model.userPhotoURL)
        #expect(saved.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path)
        let source = try #require(CGImageSourceCreateWithURL(saved as CFURL, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        #expect((properties?[kCGImagePropertyPixelWidth] as? Int ?? 0) <= AppModel.photoSide)
        model.setUserName("Marta")
        model.flushSave()
        #expect(!(try String(contentsOf: store.fileURL, encoding: .utf8)).contains("png"))

        let text = directory.appendingPathComponent("notes.txt")
        try "not a picture".write(to: text, atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) { try model.setUserPhoto(from: text) }
        #expect(model.userPhotoURL != nil)

        model.removeUserPhoto()
        #expect(model.userPhotoURL == nil)
    }
}
#endif

/// A stream the test feeds by hand: words, then the end, when it says so.
final class HandFedProvider: ChatProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var feed: AsyncThrowingStream<StreamEvent, Error>.Continuation?

    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in lock.withLock { feed = continuation } }
    }

    var started: Bool { lock.withLock { feed != nil } }
    func say(_ words: String) { _ = lock.withLock { feed?.yield(.text(words)) } }
    func end() { lock.withLock { feed?.finish() } }
}

@MainActor
@Suite("A reply while it streams")
struct LiveReplyTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test func theWordsStayWithTheirBubbleUntilTheStreamEnds() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = HandFedProvider()
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in provider }
        let agent = try #require(model.agents.first)

        model.send("deposits?", to: agent.id)
        await eventually { provider.started }
        provider.say("Two came in: ")
        provider.say("Villa Olivar and the flats.")
        let reply = try #require(model.messages(for: agent.id).last)
        await eventually { model.liveText(for: reply.id)?.text == "Two came in: Villa Olivar and the flats." }
        // The chat's conversation is not touched piece by piece.
        #expect(model.messages(for: agent.id).last?.content == "")

        provider.end()
        await model.waitForReply(agent.id)
        #expect(model.liveText(for: reply.id) == nil)
        #expect(model.messages(for: agent.id).last?.content == "Two came in: Villa Olivar and the flats.")
    }

    @Test func stoppingKeepsWhatWasSaid() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = HandFedProvider()
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { _, _ in provider }
        let agent = try #require(model.agents.first)

        model.send("deposits?", to: agent.id)
        await eventually { provider.started }
        provider.say("Two came in so far")
        let reply = try #require(model.messages(for: agent.id).last)
        await eventually { model.liveText(for: reply.id)?.text == "Two came in so far" }
        model.stop(agent.id)
        await model.waitForReply(agent.id)
        #expect(model.liveText(for: reply.id) == nil)
        #expect(model.messages(for: agent.id).last { $0.id == reply.id }?.content == "Two came in so far")
    }
}
