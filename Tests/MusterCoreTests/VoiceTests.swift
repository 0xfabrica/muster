import Foundation
import MusterCore
import Testing

final class FakeVoice: VoiceSpeaker, @unchecked Sendable {
    var spoken: [(text: String, voice: String?)] = []
    func speak(_ text: String, voice: String?) async { spoken.append((text, voice)) }
    func stop() {}
    func voices() -> [String] { ["Samantha"] }
}

/// Whether something was called, from any thread.
final class Asked: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func mark() { lock.withLock { count += 1 } }
    var happened: Bool { lock.withLock { count > 0 } }
}

final class RecordingAudio: AudioPlaying, @unchecked Sendable {
    var played: [Data] = []
    func play(_ data: Data) async throws { played.append(data) }
    func stop() {}
}

@Suite("Voice notes")
struct VoiceNoteTests {
    @Test func clipStopsAtASentence() {
        let long = String(repeating: "One two. ", count: 80)
        let clip = VoiceNote.clip(long)
        #expect(clip.count <= VoiceNote.limit)
        #expect(clip.hasSuffix("."))
        #expect(VoiceNote.clip("**Three** check-ins.") == "Three check-ins.")
    }

    @Test func theSpeechRequestIsTheDocumentedEndpoint() throws {
        let request = SpeechRequest.openAI(
            baseURL: URL(string: "https://api.openai.com/v1")!, key: "sk-test", text: "Hello", voice: "nova"
        )
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/audio/speech")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        let body = try #require(request.httpBody)
        let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: String])
        #expect(object["model"] == "tts-1")
        #expect(object["input"] == "Hello")
        #expect(object["voice"] == "nova")
    }

    @Test func anOlderRoutineWithoutAloudStillOpens() throws {
        let routine = Routine(
            agentID: UUID(), title: "Brief", instructions: "Go.",
            schedule: .daily(hour: 8), nextRun: Date(timeIntervalSince1970: 1_800_000_000), aloud: true
        )
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(routine)) as? [String: Any])
        object.removeValue(forKey: "aloud")
        let decoded = try JSONDecoder().decode(Routine.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded.aloud == false)
        #expect(decoded.title == "Brief")
    }
}

@MainActor
@Suite("Voice notes in the harness", .serialized)
struct VoiceHarnessTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    func harness(
        _ provider: ScriptedProvider, voice: FakeVoice, audio: RecordingAudio = RecordingAudio(),
        fetch: @escaping @Sendable (URLRequest) async throws -> Data = { _ in Data() }
    ) -> AppModel {
        AppModel.offline(
            store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider },
            voice: voice, speechFetch: fetch, audio: audio
        ).offeringEveryTool()
    }

    @Test func aNoteIsSpokenAndKept() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let voice = FakeVoice()
        let provider = ScriptedProvider([
            [call("voice_note", #"{"text":"Three check-ins. One needs you."}"#)],
            [.text("Said.")],
        ])
        let model = harness(provider, voice: voice)
        let agent = try #require(model.agents.first)
        model.send("tell me", to: agent.id)
        await model.waitForReply(agent.id)

        let note = try #require(model.messages(for: agent.id).compactMap(\.voiceNote).first)
        #expect(note.text == "Three check-ins. One needs you.")
        #expect(voice.spoken.map(\.text) == [note.text])
        #expect(voice.spoken.first?.voice == nil)
        #expect(provider.received.last?.turns.last?.content?.contains("do not repeat") == true)
        #expect(model.state.conversation(for: agent.id).turns(instructions: "").contains { $0.content == note.text })
    }

    @Test func anElevenLabsVoiceSpeaksTheNoteWhenOneIsPicked() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let voice = FakeVoice()
        let audio = RecordingAudio()
        let provider = ScriptedProvider([
            [call("voice_note", #"{"text":"Tres entradas hoy."}"#)],
            [.text("Said.")],
        ])
        let model = harness(provider, voice: voice, audio: audio) { request in
            let fromElevenLabs = request.url?.absoluteString == "https://api.elevenlabs.io/v1/text-to-speech/voice-1"
                && request.value(forHTTPHeaderField: "xi-api-key") == "sk-test"
            return Data((fromElevenLabs ? "eleven" : "other").utf8)
        }
        model.setSpeech(SpeechChoice(elevenLabsVoice: ElevenLabs.Voice(id: "voice-1", name: "Lucía")))
        let agent = try #require(model.agents.first)
        model.send("tell me", to: agent.id)
        await model.waitForReply(agent.id)

        #expect(audio.played == [Data("eleven".utf8)])
        #expect(voice.spoken.isEmpty)
        #expect(model.voiceCaption == "ElevenLabs · Lucía")
    }

    @Test func elevenLabsVoicesAreReadFromTheAccount() throws {
        let json = #"{"voices":[{"voice_id":"b","name":"Lucía"},{"voice_id":"a","name":"Adam"}]}"#
        #expect(try ElevenLabs.voices(from: Data(json.utf8)).map(\.name) == ["Adam", "Lucía"])
    }

    @Test func aLongNoteIsRefused() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let voice = FakeVoice()
        let text = String(repeating: "a", count: VoiceNote.limit + 1)
        let provider = ScriptedProvider([
            [call("voice_note", #"{"text":"\#(text)"}"#)],
            [.text("Too long.")],
        ])
        let model = harness(provider, voice: voice)
        let agent = try #require(model.agents.first)
        model.send("read this", to: agent.id)
        await model.waitForReply(agent.id)
        #expect(voice.spoken.isEmpty)
        #expect(model.messages(for: agent.id).compactMap(\.voiceNote).isEmpty)
        #expect(provider.received.last?.turns.last?.content?.contains("Shorten") == true)
    }

    @Test func anAloudRoutineSpeaksTheReply() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let voice = FakeVoice()
        let provider = ScriptedProvider(text: "Three check-ins. One needs you.")
        let model = harness(provider, voice: voice)
        let agent = try #require(model.agents.first)
        let routine = model.addRoutine(
            for: agent.id, title: "Morning brief", instructions: "Summarise today.",
            schedule: .daily(hour: 8), aloud: true
        )
        model.runRoutineNow(routine.id)
        await model.waitForReply(agent.id)
        #expect(voice.spoken.map(\.text) == ["Three check-ins. One needs you."])
        let messages = model.messages(for: agent.id)
        #expect(messages.last?.voiceNote?.text == "Three check-ins. One needs you.")
        #expect(messages.last?.content.isEmpty == true)
    }

    @Test func aQuietRoutineStaysQuiet() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let voice = FakeVoice()
        let provider = ScriptedProvider(text: "Nothing urgent.")
        let model = harness(provider, voice: voice)
        let agent = try #require(model.agents.first)
        let routine = model.addRoutine(
            for: agent.id, title: "Brief", instructions: "Go.", schedule: .daily(hour: 8)
        )
        model.runRoutineNow(routine.id)
        await model.waitForReply(agent.id)
        #expect(voice.spoken.isEmpty)
        #expect(model.messages(for: agent.id).last?.content == "Nothing urgent.")
    }

    @Test func aProviderVoiceSendsOnlyTheWords() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let voice = FakeVoice()
        let audio = RecordingAudio()
        let fetched = Locked<[URLRequest]>([])
        let provider = ScriptedProvider([
            [call("voice_note", #"{"text":"Hello"}"#)],
            [.text("Said.")],
        ])
        let model = harness(provider, voice: voice, audio: audio) { request in
            fetched.value.append(request)
            return Data("audio".utf8)
        }
        var speech = model.state.speech
        speech.useProvider = true
        speech.providerVoice = "nova"
        model.setSpeech(speech)
        let agent = try #require(model.agents.first)
        model.send("say hi", to: agent.id)
        await model.waitForReply(agent.id)

        #expect(voice.spoken.isEmpty)
        #expect(audio.played == [Data("audio".utf8)])
        let request = try #require(fetched.value.first)
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/audio/speech")
        let body = try #require(request.httpBody)
        let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: String])
        #expect(object["input"] == "Hello")
        #expect(object["voice"] == "nova")
        #expect(object["model"] == "tts-1")
    }

    @Test func withoutAKeyTheMacSpeaksInstead() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let voice = FakeVoice()
        let provider = ScriptedProvider([[call("voice_note", #"{"text":"Hello"}"#)], [.text("Said.")]])
        // The empty OpenAI key is in place before the model reads its keys: set afterwards, the
        // preload could still see the fallback and this test went out to the real network.
        var saved = AppState.initial()
        saved.speech.useProvider = true
        try store.save(saved)
        let secrets = MemorySecrets()
        secrets.fallback = "sk-test"
        let openai = try #require(saved.providers.first { $0.name == "OpenAI" })
        secrets.values[openai.id.uuidString] = ""
        let asked = Asked()
        let model = AppModel.offline(
            store: store, secrets: secrets, makeProvider: { _, _ in provider }, voice: voice,
            speechFetch: { _ in asked.mark(); return Data() }
        ).offeringEveryTool()
        let agent = try #require(model.agents.first)
        model.send("say hi", to: agent.id)
        await model.waitForReply(agent.id)
        #expect(voice.spoken.map(\.text) == ["Hello"])
        #expect(!asked.happened)
    }
}
