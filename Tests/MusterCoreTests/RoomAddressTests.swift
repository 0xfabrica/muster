import Foundation
@testable import MusterCore
import Testing

@Suite("Who a room message is for")
struct RoomAddressTests {
    static let crew = ["CMO", "VP of Growth", "CTO", "CAIO"].map { Agent(name: $0, providerID: UUID(), model: "m") }

    /// The address with names in place of ids, so a failure reads as words.
    func read(_ text: String) -> String {
        func names(_ ids: [UUID]) -> String { ids.compactMap { id in Self.crew.first { $0.id == id }?.name }.joined(separator: "+") }
        return switch RoomAddress.read(text, among: Self.crew) {
        case .everyone: "everyone"
        case let .everyoneBut(ids): "but " + names(ids)
        case .theRest: "rest"
        case let .named(ids): names(ids)
        case .unclear: "unclear"
        }
    }

    @Test(arguments: [
        "el resto que tal lo veis", "el resto como lo veis?", "¿Y el resto?", "y los demás", "los demás qué opináis",
        "vale, y el resto cómo lo ve?", "what about the others?", "the rest of you, thoughts?", "anyone else?",
        "alguien más?", "qué opina el resto del equipo?", "pregunta al resto", "the rest, what do you think",
    ])
    func theRestIsCalled(_ text: String) { #expect(read(text) == "rest") }

    @Test(arguments: [
        "arregla el resto", "el resto está bien, sigue", "el resto de los archivos cómo quedan?", "fix the rest",
        "and the rest of the files?", "haz los otros cambios", "sí", "dale", "tengo seis habitaciones en mi país",
        "ask the guys at the bank", "habla con el equipo", "cambia \"si queréis\" por \"si quieres\"",
        "el CTO dijo que no", "qué te dijo CMO ayer sobre esto", "CMO ha terminado?",
    ])
    func thingsAndPeopleTalkedAboutCallNobody(_ text: String) { #expect(read(text) == "unclear") }

    @Test(arguments: [
        "pongamonos manos a la obra guys", "¿qué opináis?", "cómo lo veis", "entre todos, revisad esto",
        "equipo, empezamos", "buenas chicos", "everyone: review this", "todos, a trabajar", "qué opinan?", "a ver qué os parece",
    ])
    func severalPeopleAreCalled(_ text: String) { #expect(read(text) == "everyone") }

    @Test func aNudgeHasNoRequestOfItsOwn() {
        for text in ["?", "??", "¿?", "hola?", "Hola??", "y?", "¿y bien?", "seguís ahí?", "anyone?", "hello?!"] {
            #expect(RoomAddress.isNudge(text), "\(text)")
        }
        for text in ["hola", "hola, qué tal va?", "y el resto?", "por qué?", "👍", "!", "cuál?", "listo?"] {
            #expect(!RoomAddress.isNudge(text), "\(text)")
        }
    }

    @Test(arguments: [
        ("CTO, mira esto", "CTO"), ("cto puedes revisarlo", "CTO"), ("y tú CMO?", "CMO"), ("what do you think, VP of Growth?", "VP of Growth"),
        ("CTO y CAIO, qué decís?", "CTO+CAIO"), ("todos menos CMO", "but CMO"), ("everyone except CTO and CMO, go", "but CTO+CMO"),
    ])
    func namesNeedNoAt(_ text: String, _ who: String) { #expect(read(text) == who) }
}

@MainActor
@Suite("A room answers whoever it should")
struct RoomTurnTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    /// Lead on Anthropic, Rentals on xAI and Fleet on OpenAI.
    func room(_ scripts: [String: ScriptedProvider]) throws -> (AppModel, Room) {
        let store = StateStore(fileURL: directory.appendingPathComponent("state.json"))
        try store.save(AppState.demo())
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { config, _ in
            scripts[config.name] ?? ScriptedProvider(text: "ok")
        }
        let ids = Dictionary(uniqueKeysWithValues: model.agents.map { ($0.name, $0.id) })
        return (model, model.addRoom(name: "Offsite", memberIDs: [ids["Lead"]!, ids["Rentals"]!, ids["Fleet"]!]))
    }

    func said(_ model: AppModel, _ room: Room) -> [String] {
        model.room(room.id)!.messages.map { message in
            let who = message.author.flatMap { model.agent($0)?.name } ?? "you"
            return message.activity == nil ? who : "\(who) saved"
        }
    }

    @Test func theRestIsEveryoneWhoHasNotAnswered() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, room) = try room([:])
        model.post("@Lead how is it going?", to: room.id)
        await model.waitForRoom(room.id)
        model.post("el resto que tal lo veis", to: room.id)
        #expect(model.isBusy(room: room.id))
        await model.waitForRoom(room.id)
        #expect(said(model, room) == ["you", "Lead", "you", "Rentals", "Fleet"])
        #expect((model.roomWriters[room.id] ?? []).isEmpty)

        // Lead has not answered this last one, so now the rest is Lead.
        model.post("y los demás?", to: room.id)
        await model.waitForRoom(room.id)
        #expect(said(model, room).suffix(2) == ["you", "Lead"])
    }

    @Test func aBareQuestionMarkGoesToWhoeverStillOwesAnAnswer() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        // Fleet says nothing, twice, to the message for everyone; the "?" is for Fleet alone.
        let fleet = ScriptedProvider([[], [], [.text("Listo, por mi parte bien.")]])
        let (model, room) = try room(["OpenAI": fleet])
        model.post("¿qué opináis del plan?", to: room.id)
        await model.waitForRoom(room.id)
        model.post("?", to: room.id)
        await model.waitForRoom(room.id)
        #expect(said(model, room) == ["you", "Lead", "Rentals", "Fleet", "you", "Fleet"])
        #expect(model.room(room.id)?.messages.last?.content == "Listo, por mi parte bien.")
        let prompt = fleet.received.last?.turns.compactMap(\.content).joined(separator: "\n") ?? ""
        #expect(prompt.contains("What waits for you is") && prompt.contains("qué opináis del plan"))

        // Nobody owes anything now: the last speaker says where things stand.
        model.post("hola?", to: room.id)
        await model.waitForRoom(room.id)
        #expect(said(model, room).suffix(2) == ["you", "Fleet"])
    }

    @Test func aTurnWithNoWordsIsAskedOnceMore() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let lead = ScriptedProvider([[.thinking("Hmm.")], [.text("Aquí estoy.")]])
        let (model, room) = try room(["Anthropic": lead])
        model.post("cómo va", to: room.id)
        await model.waitForRoom(room.id)
        #expect(model.room(room.id)?.messages.last?.content == "Aquí estoy.")
        #expect(lead.received.count == 2)
    }

    @Test func savingAMemoryIsNotAnAnswer() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let save = StreamEvent.toolCall(ToolCall(id: "m", name: "remember", arguments: #"{"fact":"Say agent, not companion.","share_with_crew":true}"#))
        let lead = ScriptedProvider([[save], [save, .text("Hecho: desde ahora, agente.")]])
        let (model, room) = try room(["Anthropic": lead])
        model.post("no digas compañero", to: room.id)
        await model.waitForRoom(room.id)

        #expect(said(model, room) == ["you", "Lead", "Lead saved"])
        #expect(model.room(room.id)?.messages[1].content == "Hecho: desde ahora, agente.")
        #expect(model.crewMemories.filter { $0.text.contains("companion") }.count == 1)
        // The second call carries the result of the first, as every provider requires.
        #expect(lead.received.last?.turns.last?.role == .tool)
    }

    @Test func aTeammateThatNeverFindsWordsSaysSo() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let save = StreamEvent.toolCall(ToolCall(id: "m", name: "remember", arguments: #"{"fact":"A fact."}"#))
        let (model, room) = try room(["Anthropic": ScriptedProvider([[save], []])])
        model.post("hola", to: room.id)
        await model.waitForRoom(room.id)
        #expect(model.room(room.id)?.messages.contains { $0.isError && $0.content.contains("empty reply") } == true)
    }
}
