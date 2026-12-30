import Foundation
import MusterCore
import Testing

@MainActor
@Suite("Rooms")
struct RoomTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    /// The demo crew with a fresh room of Lead (host), Rentals and Fleet.
    /// Lead runs on Anthropic, Rentals on xAI, Fleet on OpenAI.
    func room(_ scripts: [String: ScriptedProvider]) throws -> (AppModel, Room, [String: UUID]) {
        try store.save(AppState.demo())
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { config, _ in
            scripts[config.name] ?? ScriptedProvider(text: "ok")
        }
        let ids = Dictionary(uniqueKeysWithValues: model.agents.map { ($0.name, $0.id) })
        let room = model.addRoom(name: "Offsite", memberIDs: [ids["Lead"]!, ids["Rentals"]!, ids["Fleet"]!])
        return (model, room, ids)
    }

    func authors(_ model: AppModel, _ room: Room, _ ids: [String: UUID]) -> [String] {
        let names = Dictionary(uniqueKeysWithValues: ids.map { ($1, $0) })
        return model.room(room.id)!.messages.map { $0.author.flatMap { names[$0] } ?? "you" }
    }

    @Test func theHostAnswersWhenNobodyIsMentioned() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, room, ids) = try self.room(["Anthropic": ScriptedProvider(text: "On it.")])

        model.post("plan the offsite", to: room.id)
        #expect(model.isBusy(room: room.id))
        await model.waitForRoom(room.id)

        #expect(authors(model, room, ids) == ["you", "Lead"])
        #expect(model.room(room.id)?.messages.last?.content == "On it.")
        #expect(!model.isBusy(room: room.id))
        model.flushSave()
        #expect(try store.load()?.rooms.first { $0.id == room.id }?.messages.count == 2)
    }

    @Test func aTeammateReactsToThePersonsLineInARoom() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let react = StreamEvent.toolCall(ToolCall(id: "r", name: "react", arguments: #"{"emoji":"🎉"}"#))
        let (model, room, ids) = try self.room(["Anthropic": ScriptedProvider([[react, react]])])

        model.post("we closed the deal", to: room.id)
        await model.waitForRoom(room.id)

        // Only the reaction: no empty line from Lead, and the emoji once.
        #expect(authors(model, room, ids) == ["you"])
        let line = try #require(model.room(room.id)?.messages.last)
        #expect(line.reactions?.map(\.emoji) == ["🎉"])
    }

    @Test func teammatesPassTheFloorByMentioningEachOther() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let lead = ScriptedProvider([
            [.text("@Rentals find a place for 12. @Fleet sort the airport run.")],
            [.text("Villa Olivar plus the minibus is 2,960 €. Marta, which villa?")],
        ])
        let rentals = ScriptedProvider(text: "Villa Olivar, 2,600 € for 3 nights. @Lead")
        let fleet = ScriptedProvider(text: "Minibus from AGP, 180 € each way.")
        let (model, room, ids) = try self.room(["Anthropic": lead, "xAI": rentals, "OpenAI": fleet])

        model.post("plan the offsite for 12", to: room.id)
        await model.waitForRoom(room.id)

        // Lead mentions Rentals then Fleet; Rentals hands back to Lead; Fleet mentions nobody.
        #expect(authors(model, room, ids) == ["you", "Lead", "Rentals", "Fleet", "Lead"])

        // Fleet reads everyone else's lines as named user turns, merged into one.
        let fleetTurns = try #require(fleet.received.first?.turns)
        #expect(fleetTurns.first?.role == .system)
        #expect(fleetTurns.first?.content?.contains("Rentals") == true)
        // The harness's note on the time comes just before the thread, which stays one turn.
        #expect(fleetTurns.dropFirst().map(\.role) == [.user, .user])
        #expect(fleetTurns[1].content?.hasPrefix("[Muster harness] Now:") == true)
        let transcript = try #require(fleetTurns.last?.content)
        #expect(transcript.contains("Lead: @Rentals find a place"))
        // Both were named by Lead, so they speak at once; Lead hears the two of them after.
        #expect(!transcript.contains("Rentals: Villa Olivar"))
        #expect(fleetTurns.contains { $0.content?.contains("Lead named you just now") == true })
        let heard = try #require(lead.received.last?.turns.last?.content)
        #expect(heard.contains("Rentals: Villa Olivar") && heard.contains("Fleet: Minibus"))
        // Rooms are for talking: work goes to the teammate's own chat; reactions, room memory and voice notes stay.
        #expect(fleet.received.first?.tools.map(\.name) == ["work_on_it", "react", "remember", "forget", "voice_note"])
    }

    @Test func mentioningSomeoneSkipsTheHost() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, room, ids) = try self.room(["OpenAI": ScriptedProvider(text: "Booked.")])

        model.post("@fleet book the minibus", to: room.id)
        await model.waitForRoom(room.id)

        #expect(authors(model, room, ids) == ["you", "Fleet"])
    }

    @Test func unmentionedFollowUpStaysWithActiveSpeakerAndTellsThemTheyHaveTheFloor() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fleet = ScriptedProvider([
            [.text("¿Es ese el WhatsApp de ventas?")],
            [.text("Perfecto, confirmado.")],
        ])
        let lead = ScriptedProvider(text: "Lead should not hijack an active Fleet thread.")
        let (model, room, ids) = try self.room(["Anthropic": lead, "OpenAI": fleet])

        model.post("@fleet revisa la landing", to: room.id)
        await model.waitForRoom(room.id)
        model.post("si", to: room.id)
        await model.waitForRoom(room.id)

        #expect(authors(model, room, ids) == ["you", "Fleet", "you", "Fleet"])
        #expect(lead.received.isEmpty)
        let secondPrompt = fleet.received.last?.turns.map { $0.content ?? "" }.joined(separator: "\n") ?? ""
        #expect(secondPrompt.contains("It is your turn to reply"))
        #expect(!secondPrompt.contains("You may speak only if the current teammate explicitly @mentions you"))
    }

    @Test func anEmptyRoomReplyShowsAnErrorInsteadOfVanishing() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let silent = ScriptedProvider([[]])
        let (model, room, ids) = try self.room(["Anthropic": silent])

        model.post("prueba ahora", to: room.id)
        await model.waitForRoom(room.id)

        #expect(authors(model, room, ids) == ["you", "Lead"])
        let last = try #require(model.room(room.id)?.messages.last)
        #expect(last.isError)
        #expect(last.content.contains("empty reply"))
    }

    @Test func aChattyRoomStopsAtTheTurnLimit() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        // Lead and Rentals keep mentioning each other forever.
        let pingPong = (0..<10).map { _ in [StreamEvent.text("@Rentals your turn")] }
        let pongPing = (0..<10).map { _ in [StreamEvent.text("@Lead your turn")] }
        let (model, room, _) = try self.room([
            "Anthropic": ScriptedProvider(pingPong), "xAI": ScriptedProvider(pongPing),
        ])

        model.post("go", to: room.id)
        await model.waitForRoom(room.id)

        let lines = model.room(room.id)!.messages.filter { $0.author != nil }
        #expect(lines.count == AppModel.maxTurnsPerTeammate * 2)
        #expect(lines.count <= AppModel.maxRoomTurns)
    }

    @Test func mentionsAreWholeNamesInOrder() {
        let fleet = Agent(name: "Fleet", providerID: UUID(), model: "m")
        let sales = Agent(name: "Sales Outbound", providerID: UUID(), model: "m")
        let crew = [fleet, sales]
        #expect(AppModel.mentions(in: "@sales outbound then @Fleet", among: crew) == [sales.id, fleet.id])
        #expect(AppModel.mentions(in: "@Fleetwood and mail@fleet.com", among: crew).isEmpty)
        #expect(AppModel.mentions(in: "no one", among: crew).isEmpty)
        // A name saved with a stray space still answers to @Name, before a comma or at the end.
        let cto = Agent(name: "CTO ", providerID: UUID(), model: "m")
        #expect(AppModel.mentions(in: "@CTO, look", among: [cto]) == [cto.id])
        #expect(AppModel.mentions(in: "@CTO", among: [cto]) == [cto.id])
    }

    @Test func deletingATeammateTakesThemOutOfRooms() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, room, ids) = try self.room([:])
        model.deleteAgent(ids["Rentals"]!)
        #expect(model.room(room.id)?.memberIDs == [ids["Lead"]!, ids["Fleet"]!])
    }

    @Test func selectingARoomClearsTheTeammateAndBack() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, room, ids) = try self.room([:])
        #expect(model.selectedRoomID == room.id)
        #expect(model.selectedAgentID == nil)
        model.selectedAgentID = ids["Fleet"]
        #expect(model.selectedRoomID == nil)
    }

    @Test func stateFromBeforeRoomsStillOpens() throws {
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(AppState.initial())) as! [String: Any]
        json.removeValue(forKey: "rooms")
        let state = try JSONDecoder().decode(AppState.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(state.rooms.isEmpty)
        #expect(state.agents.count == 1)
    }
}

@MainActor
@Suite("Posting in a room", .serialized)
struct RoomPostTests {
    @Test func aTeammateTellsARoomForRealAndItShowsThere() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("post_in_room", #"{"room":"Office","text":"Good leads: pipes and concrete structures."}"#)],
            [.text("Posted it in Office.")],
        ])
        let model = AppModel.offline(store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
                             secrets: MemorySecrets.keyed) { _, _ in provider }
        let first = try #require(model.agents.first)
        let second = model.addAgent()
        let room = model.addRoom(name: "Office", memberIDs: [first.id, second.id])

        model.send("tell the office what a good lead is", to: first.id)
        await model.waitForReply(first.id)

        let posted = try #require(model.room(room.id)?.messages.last)
        #expect(posted.content == "Good leads: pipes and concrete structures.")
        #expect(posted.author == first.id)
        #expect(model.messages(for: first.id).contains { $0.activity?.kind == .roomPost && $0.activity?.app == "Office" })
        // Offered only for rooms it sits in.
        let offered = provider.received.first?.tools.first { $0.name == "post_in_room" }
        #expect(offered != nil)
    }

    @Test func toolCallsWrittenAsTextAreTakenOut() {
        let leaked = """
        Lo miro.
        <run_command>cd ~/example; ls</run_command>
        <run_command>find ~ -maxdepth 4 -name example</｜DSML｜parameter>
        Hecho.
        """
        #expect(ToolMarkup.strip(leaked) == "Lo miro.\n\nHecho.")
        #expect(ToolMarkup.strip("A <my_component> prop, and plain text.") == "A <my_component> prop, and plain text.")
        // The shape Claude Code writes when a brain has no tools to call.
        let invoked = "<invoke name=\"read_file\">\n<parameter name=\"path\">a.md</parameter>\n</invoke>"
        #expect(ToolMarkup.strip(invoked) == "")
    }

    @Test func workTakenOnInARoomRunsInTheTeammatesChatAndComesBack() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            // In the room: says it is on it and hands the work to its own chat.
            [.text("Lo miro en el repo."), call("work_on_it", #"{"task":"Check whether /dashboard/agent exists"}"#)],
            // In its own chat: posts the finding back.
            [call("post_in_room", #"{"room":"Office","text":"It exists: src/app/dashboard/agent."}"#)],
            [.text("Posted.")],
        ])
        let model = AppModel.offline(store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
                             secrets: MemorySecrets.keyed) { _, _ in provider }
        let lead = try #require(model.agents.first)
        let room = model.addRoom(name: "Office", memberIDs: [lead.id])

        model.post("@\(lead.name) does the agent page exist?", to: room.id)
        await model.waitForRoom(room.id)
        await model.waitForReply(lead.id)

        let asked = try #require(model.messages(for: lead.id).first { $0.role == .user })
        #expect(asked.content == "From Office: Check whether /dashboard/agent exists")
        let lines = model.room(room.id)?.messages.map(\.content) ?? []
        #expect(lines.contains("Lo miro en el repo."))
        #expect(lines.last == "It exists: src/app/dashboard/agent.")
    }

    @Test func aRoomAndItsBriefKnowMusterHoldsTheMailbox() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [.text("On it."), call("work_on_it", #"{"task":"Send a test email via SMTP; find the credentials in .env"}"#)],
            [.text("Drafted.")],
        ])
        let model = AppModel.offline(store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
                             secrets: MemorySecrets.keyed) { _, _ in provider }
        _ = try model.saveMailAccount(MailAccount(address: "hola@example.com", name: "", host: "smtp.ionos.es", port: 587, security: .startTLS), password: "p")
        let lead = try #require(model.agents.first)
        let room = model.addRoom(name: "Office", memberIDs: [lead.id])

        model.post("@\(lead.name) prueba a enviar un correo", to: room.id)
        await model.waitForRoom(room.id)
        await model.waitForReply(lead.id)

        let roomSystem = provider.received.first?.turns.first?.content ?? ""
        #expect(roomSystem.contains("hola@example.com"))
        #expect(roomSystem.contains("draft_email"))
        let brief = try #require(model.messages(for: lead.id).first { $0.role == .user })
        #expect(brief.context?.contains("Never look for SMTP settings") == true)
    }

    @Test func aVoiceNoteInARoomIsSaidAndKeptAsWords() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([[call("voice_note", #"{"text":"Hola equipo, todo listo."}"#)]])
        let voice = FakeVoice()
        let model = AppModel.offline(store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
                             secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider }, voice: voice)
        let lead = try #require(model.agents.first)
        let room = model.addRoom(name: "Office", memberIDs: [lead.id])

        model.post("@\(lead.name) send us an audio", to: room.id)
        await model.waitForRoom(room.id)

        let line = try #require(model.room(room.id)?.messages.last)
        #expect(line.voiceNote?.text == "Hola equipo, todo listo.")
        #expect(line.content == "Hola equipo, todo listo.")
        #expect(voice.spoken.map(\.text) == ["Hola equipo, todo listo."])
    }

    @Test func aDraftMadeForARoomShowsThereAndIsTheSameCard() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("work_on_it", #"{"task":"Email a test to ana@example.com saying PRUEBA"}"#)],
            // It took the work on without a word, so it is asked for them before the work starts.
            [.text("On it.")],
            [call("draft_email", #"{"to":["ana@example.com"],"subject":"PRUEBA","body":"PRUEBA"}"#)],
            [.text("Drafted.")],
        ])
        let model = AppModel.offline(store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
                             secrets: MemorySecrets.keyed) { _, _ in provider }
        let lead = try #require(model.agents.first)
        let room = model.addRoom(name: "Office", memberIDs: [lead.id])

        model.post("@\(lead.name) send ana a test", to: room.id)
        await model.waitForRoom(room.id)
        await model.waitForReply(lead.id)

        let line = try #require(model.room(room.id)?.messages.last { $0.shows != nil })
        #expect(line.content == "Drafted an email to ana@example.com: PRUEBA")
        let card = try #require(model.shownCard(line.shows!, of: lead.id))
        #expect(card.draft?.subject == "PRUEBA")
        #expect(model.room(room.id)?.messages.first { $0.tookOn != nil }?.content == "On it.")
    }

    @Test func whoeverAPostNamesAnswersInTheRoom() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let lead = ScriptedProvider([
            [call("post_in_room", #"{"room":"Office","text":"@CTO what does the guest see first?"}"#)],
            [.text("Asked in Office.")],
        ])
        let cto = ScriptedProvider(text: "The welcome page, in their language.")
        let ctoBrain = ProviderConfig.presets()[1].name
        let model = AppModel.offline(store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
                             secrets: MemorySecrets.keyed) { config, _ in config.name == ctoBrain ? cto : lead }
        let first = try #require(model.agents.first)
        #expect(model.provider(first.providerID)?.name != ctoBrain)
        var second = model.addAgent()
        second.name = "CTO "
        second.providerID = try #require(model.providers.first { $0.name == ctoBrain }).id
        model.updateAgent(second)
        #expect(model.agent(second.id)?.name == "CTO")
        let room = model.addRoom(name: "Office", memberIDs: [first.id, second.id])

        model.send("ask the CTO in the office", to: first.id)
        await model.waitForReply(first.id)
        await model.waitForRoom(room.id)

        let said = try #require(model.room(room.id)?.messages.last)
        #expect(said.author == second.id)
        #expect(said.content == "The welcome page, in their language.")
    }

    @Test func roomSystemPromptStaysCacheIdenticalAcrossDifferentMentions() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([[.text("First.")], [.text("Second.")], [.text("Third.")]])
        let model = AppModel.offline(store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
                                     secrets: MemorySecrets.keyed) { _, _ in provider }
        let first = try #require(model.agents.first)
        var second = model.addAgent()
        second.name = "CTO"
        model.updateAgent(second)
        let room = model.addRoom(name: "Office", memberIDs: [first.id, second.id])

        model.post("@\(first.name) quick check", to: room.id)
        await model.waitForRoom(room.id)
        model.post("Everyone: weigh in", to: room.id)
        await model.waitForRoom(room.id)

        // First call is `first` addressed individually; second wave includes `first` addressed with `everyone`.
        let firstCallSystem = try #require(provider.received.first?.turns.first?.content)
        let firstCalls = provider.received.filter { ($0.turns.first?.content ?? "").contains("You are \(first.name)") }
        #expect(firstCalls.count == 2)
        #expect(firstCalls[0].turns.first?.content == firstCalls[1].turns.first?.content)
        #expect(!firstCallSystem.contains("The latest message from"))
    }

    @Test func teammateInRoomCanRememberRoomDecisionAndOtherMembersReadIt() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [.text("Noted for the room."), call("remember", #"{"fact":"Use PostgreSQL for analytics."}"#)],
            [.text("Confirmed, PostgreSQL it is.")],
        ])
        let model = AppModel.offline(store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
                                     secrets: MemorySecrets.keyed) { _, _ in provider }
        let first = try #require(model.agents.first)
        var second = model.addAgent()
        second.name = "Architect"
        model.updateAgent(second)
        let room = model.addRoom(name: "Architecture", memberIDs: [first.id, second.id])

        model.post("@\(first.name) remember we use PostgreSQL for analytics", to: room.id)
        await model.waitForRoom(room.id)
        #expect(model.memories(in: room.id).map(\.text) == ["Use PostgreSQL for analytics."])
        #expect(model.crewMemories.isEmpty)

        model.post("@Architect what DB are we using?", to: room.id)
        await model.waitForRoom(room.id)
        let secondSystem = try #require(provider.received.last?.turns.first?.content)
        #expect(secondSystem.contains("What this room remembers:"))
        #expect(secondSystem.contains("Use PostgreSQL for analytics."))
    }

    @Test func compactRoomSummarizesLocallyAndShrinksFuturePrompts() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([[.text("Old answer alpha.")], [.text("Old answer beta.")], [.text("Fresh answer.")]])
        let model = AppModel.offline(store: StateStore(fileURL: directory.appendingPathComponent("state.json")),
                                     secrets: MemorySecrets.keyed) { _, _ in provider }
        let first = try #require(model.agents.first)
        let room = model.addRoom(name: "Office", memberIDs: [first.id])

        model.post("Alpha topic details", to: room.id)
        await model.waitForRoom(room.id)
        model.post("Beta topic details", to: room.id)
        await model.waitForRoom(room.id)

        let callsBeforeCompact = provider.received.count
        model.compactRoom(room.id)
        // Local compaction uses zero LLM calls.
        #expect(provider.received.count == callsBeforeCompact)
        let note = try #require(model.room(room.id)?.messages.last?.contextNote)
        #expect(note.kind == .rewritten)
        #expect(note.count == 4)

        model.post("Gamma topic", to: room.id)
        await model.waitForRoom(room.id)
        let turns = try #require(provider.received.last?.turns)
        #expect(turns.contains { ($0.content ?? "").contains("The room conversation so far, compacted:") })
    }
}
