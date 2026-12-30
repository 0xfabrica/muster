import Foundation

/// Calls and voice: talking with a teammate out loud, and the voice a note is said in (ADR 0018,
/// ADR 0042).
extension AppModel {
    // MARK: Calls

    /// Starts talking with a teammate out loud. One call at a time; a new one ends the last.
    /// Enforces single microphone ownership by stopping Live and Push-to-Talk first.
    public func startCall(with agentID: UUID) {
        guard agent(agentID) != nil else { return }
        if liveSession != nil { stopLive(reason: "Switched to Call") }
        cancelPushToTalk()
        endCall()
        call = Call(agentID: agentID)
        microphoneOwner = .call(agentID: agentID)
        let listener = makeListener()
        callListener = listener
        callTask = Task { [weak self] in await self?.runCall(agentID, listener: listener) }
    }

    public func endCall() {
        let endedAgent = call?.agentID
        callTask?.cancel()
        callTask = nil
        callListener?.stop()
        callListener = nil
        if call != nil { stopSpeaking() }
        call = nil
        callLevel = 0
        if let endedAgent, case .call(endedAgent) = microphoneOwner {
            microphoneOwner = .none
        }
    }

    /// Muted, the call stops listening; the teammate can still finish what it is saying.
    public func toggleCallMute() {
        guard call != nil else { return }
        call?.muted.toggle()
        if call?.muted == true { callListener?.stop() }
    }

    /// Listen, send, wait, say, and again, until the call ends.
    private func runCall(_ agentID: UUID, listener: CallListening) async {
        while !Task.isCancelled, call?.agentID == agentID {
            if call?.muted == true {
                try? await Task.sleep(for: .milliseconds(200))
                continue
            }
            call?.phase = .listening
            let heard: String?
            do {
                heard = try await listener.listen { [weak self] level in
                    Task { @MainActor in self?.callLevel = level }
                }
            } catch {
                guard !Task.isCancelled else { return }
                append(ChatMessage(role: .assistant, content: "The call ended: \(error.localizedDescription)", createdAt: clock(), isError: true), to: agentID)
                endCall()
                return
            }
            guard !Task.isCancelled, call?.muted == false else { continue }
            guard let text = heard?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
            callLevel = 0
            call?.phase = .thinking
            let asked = conversations.conversation(for: agentID).messages.count
            send(text, to: agentID, references: [], replyingTo: nil, spoken: true)
            await waitForReply(agentID)
            guard !Task.isCancelled, call?.agentID == agentID else { return }
            let answer = conversations.conversation(for: agentID).messages.dropFirst(asked)
                .filter { $0.role == .assistant && !$0.isError && $0.activity == nil }
                .map(\.content).filter { !$0.isEmpty }.joined(separator: " ")
            guard !answer.isEmpty else { continue }
            call?.phase = .speaking
            await say(VoiceNote.clip(answer))
        }
    }

    public func playVoiceNote(_ messageID: UUID) {
        if speakingMessageID == messageID {
            stopSpeaking()
            return
        }
        guard let note = conversations.conversations.lazy.compactMap({ conversation in
            conversation.messages.first { $0.id == messageID }?.voiceNote
        }).first ?? roomsOnly.lazy.compactMap({ room in
            room.messages.first { $0.id == messageID }?.voiceNote
        }).first else { return }
        stopSpeaking()
        speechTask = Task { await self.speak(note, messageID: messageID) }
    }

    public func stopSpeaking() {
        speechTask?.cancel()
        speechTask = nil
        voice.stop()
        audio.stop()
        speakingMessageID = nil
    }

    /// OpenAI is the preset with a documented speech endpoint. Nil when it should not be used.
    /// Says the words in the person's ElevenLabs voice, when one is picked and its key saved.
    /// False when it is not, or the call fails, so OpenAI or the Mac says them instead. Kept apart
    /// from `speak`: inline there, beside its `defer`, the task allocator aborted at runtime.
    private func saidWithElevenLabs(_ text: String) async -> Bool {
        guard let voice = rest.speech.elevenLabsVoice, let key = cachedSecret(ElevenLabs.secretKey), !key.isEmpty else { return false }
        guard let data = try? await speechFetch(ElevenLabs.speech(key: key, voice: voice, text: text)) else { return false }
        return (try? await audio.play(data)) != nil
    }

    private func providerSpeechRequest(_ text: String) -> URLRequest? {
        guard let openai = rest.providers.first(where: { $0.name == "OpenAI" }) else { return nil }
        let key = apiKey(for: openai.id)
        guard !key.isEmpty else { return nil }
        return SpeechRequest.openAI(baseURL: openai.baseURL, key: key, text: text, voice: rest.speech.providerVoice)
    }

    public var canUseProviderVoice: Bool {
        providerSpeechRequest("hello") != nil
    }

    public var voiceCaption: String {
        if let voice = rest.speech.elevenLabsVoice, hasElevenLabsKey { return "ElevenLabs · \(voice.name)" }
        if rest.speech.useProvider, canUseProviderVoice {
            return "OpenAI · \(rest.speech.providerVoice)"
        }
        if let name = rest.speech.macVoice { return "Mac · \(name)" }
        return "Mac"
    }

    public func macVoices() -> [String] { voice.voices() }

    /// Whether an ElevenLabs key is saved. Read from the launch-time cache, never the Keychain.
    public var hasElevenLabsKey: Bool {
        _ = keysReady
        return !(secretCache[ElevenLabs.secretKey] ?? "").isEmpty
    }

    /// Saves the key, or forgets it and the voice with it when empty.
    public func setElevenLabsKey(_ key: String) throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        try rememberSecret(key.isEmpty ? nil : key, for: ElevenLabs.secretKey)
        if key.isEmpty {
            var speech = rest.speech
            speech.elevenLabsVoice = nil
            setSpeech(speech)
        }
    }

    /// The voices in the person's ElevenLabs account. Only the key goes out.
    public func elevenLabsVoices() async throws -> [ElevenLabs.Voice] {
        guard let key = cachedSecret(ElevenLabs.secretKey), !key.isEmpty else { return [] }
        return try ElevenLabs.voices(from: await speechFetch(ElevenLabs.voicesRequest(key: key)))
    }

    /// The same list, asked for off the main thread: the system takes a moment to answer.
    public func macVoicesInBackground() async -> [String] {
        let voice = voice
        return await Task.detached { voice.voices() }.value
    }

    public func setSpeech(_ speech: SpeechChoice) {
        var choice = speech
        if !SpeechChoice.providerVoices.contains(choice.providerVoice) { choice.providerVoice = "alloy" }
        state.speech = choice
        save()
    }

    /// Says a note. A provider voice is used only when the person picked one and its key is saved;
    /// otherwise, and if that call fails, the Mac speaks.
    func speak(_ note: VoiceNote, messageID: UUID) async {
        speakingMessageID = messageID
        defer { if speakingMessageID == messageID { speakingMessageID = nil } }
        await say(note.text)
    }

    /// Turns a routine's reply into a note and says it, unless the run already spoke.
    func speakRoutine(_ routine: Routine, agentID: UUID, written: String) async {
        let messages = conversations.conversation(for: agentID).messages
        guard let start = messages.lastIndex(where: { $0.routineID == routine.id }) else { return }
        if messages[start...].contains(where: { $0.voiceNote != nil }) { return }
        stopSpeaking()
        let text = VoiceNote.clip(written)
        guard !text.isEmpty else { return }
        let note = VoiceNote(text: text)
        if let last = messages.last, last.role == .assistant, last.content == written, last.activity == nil, last.handoff == nil {
            updateMessage(last.id, in: agentID) {
                $0.content = ""
                $0.voiceNote = note
            }
            await speak(note, messageID: last.id)
        } else {
            let message = ChatMessage(role: .assistant, content: "", voiceNote: note)
            append(message, to: agentID)
            await speak(note, messageID: message.id)
        }
    }

    func useVoice(_ call: ToolCall, as agent: Agent) async -> String {
        struct Arguments: Decodable { let text: String? }
        let text = (try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)))?.text?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else { return "voice_note needs the words to say." }
        guard text.count <= VoiceNote.limit else {
            return "A voice note is at most \(VoiceNote.limit) characters. Shorten it and try again."
        }
        let note = VoiceNote(text: text)
        let message = ChatMessage(role: .assistant, content: "", voiceNote: note)
        append(message, to: agent.id)
        stopSpeaking()
        await speak(note, messageID: message.id)
        return "Played a voice note. The words are in the chat; do not repeat them."
    }

    /// Says words in the voice the person picked: ElevenLabs, then the provider's, then the Mac's.
    func say(_ text: String) async {
        guard !Task.isCancelled else { return }
        if await saidWithElevenLabs(text) { return }
        guard !Task.isCancelled else { return }
        if rest.speech.useProvider, let request = providerSpeechRequest(text) {
            do {
                let data = try await speechFetch(request)
                guard !Task.isCancelled else { return }
                try await audio.play(data)
                return
            } catch {
                // The words still get said unless cancelled.
                guard !Task.isCancelled else { return }
            }
        }
        guard !Task.isCancelled else { return }
        await voice.speak(text, voice: rest.speech.macVoice)
    }
}
