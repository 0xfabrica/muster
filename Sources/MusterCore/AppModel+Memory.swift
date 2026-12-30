import Foundation

/// Memory and recall: the facts a teammate keeps, and what it brings back from its other chats (ADR
/// 0007, ADR 0010).
extension AppModel {
    // MARK: Memory

    /// What one teammate remembers on its own, oldest first.
    public func memories(of agentID: UUID) -> [Memory] {
        rest.memories.filter { $0.ownerID == agentID && $0.roomID == nil }
    }

    /// What one room decided and keeps across turns, oldest first.
    public func memories(in roomID: UUID) -> [Memory] {
        rest.memories.filter { $0.roomID == roomID }
    }

    /// What every teammate knows.
    public var crewMemories: [Memory] {
        rest.memories.filter(\.isShared)
    }

    @discardableResult
    public func addMemory(_ text: String, owner: UUID?, roomID: UUID? = nil) -> Memory? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let effectiveOwner = roomID == nil ? owner : nil
        // The same fact twice is noise: keep the one already there.
        if let existing = rest.memories.first(where: {
            $0.ownerID == effectiveOwner
                && $0.roomID == roomID
                && $0.text.compare(text, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) {
            return existing
        }
        let memory = Memory(text: text, ownerID: effectiveOwner, roomID: roomID)
        state.memories.append(memory)
        save()
        return memory
    }

    public func updateMemory(_ memory: Memory) {
        guard let index = rest.memories.firstIndex(where: { $0.id == memory.id }) else { return }
        let text = memory.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            state.memories.remove(at: index)
        } else {
            state.memories[index] = memory
            state.memories[index].text = text
        }
        save()
    }

    public func deleteMemory(_ id: UUID) {
        state.memories.removeAll { $0.id == id }
        save()
    }

    /// The part of a system prompt that carries memory, or nil when there is nothing to carry.
    func memoryPrompt(for agent: Agent, in roomID: UUID? = nil) -> String? {
        let own = memories(of: agent.id).suffix(Self.memoryLimit)
        let roomScoped = roomID.map { memories(in: $0).suffix(Self.memoryLimit) } ?? []
        let shared = crewMemories.suffix(Self.memoryLimit)
        guard !own.isEmpty || !roomScoped.isEmpty || !shared.isEmpty else { return nil }
        var lines: [String] = []
        if !own.isEmpty {
            lines.append("What you remember from earlier work:")
            lines += own.map { "- \($0.text)" }
        }
        if !roomScoped.isEmpty {
            lines.append("What this room remembers:")
            lines += roomScoped.map { "- \($0.text)" }
        }
        if !shared.isEmpty {
            lines.append("What the whole crew knows:")
            lines += shared.map { "- \($0.text)" }
        }
        return lines.joined(separator: "\n")
    }

    /// Facts per list that go into a prompt; older ones stay saved but rest.
    public static let memoryLimit = 60

    // MARK: Recall

    /// Messages a teammate recalls from each other conversation it is part of, newest last.
    public static let recallMessages = 12
    /// Longest a recalled message may be before it is cut.
    public static let recallCharacters = 280
    /// Rooms recalled at most, the most recently active first.
    public static let recallRooms = 3

    /// Today's date, and what the teammate said and heard elsewhere: its private chat with the
    /// person when it speaks in a room, and the rooms it sits in. `roomID` is where it is now,
    /// nil for its private chat. Nobody recalls a conversation it was not part of.
    func recallPrompt(for agent: Agent, in roomID: UUID?) -> String {
        var lines = ["Now: \(Self.longDate.string(from: clock()))."]

        func line(_ message: ChatMessage, speaker: String) -> String {
            var text = message.content
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespaces)
            if text.count > Self.recallCharacters {
                text = String(text.prefix(Self.recallCharacters - 1)) + "…"
            }
            return "- \(Self.shortDate.string(from: message.createdAt)) · \(speaker): \(text)"
        }
        func recallable(_ messages: [ChatMessage]) -> ArraySlice<ChatMessage> {
            messages.filter {
                !$0.isError && $0.activity == nil && $0.handoff == nil
                    && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }.suffix(Self.recallMessages)
        }

        if roomID != nil {
            let chat = recallable(messages(for: agent.id))
            if !chat.isEmpty {
                lines.append("""
                Your private chat with \(userName), most recent last. Only you and \(userName) saw it; \
                bring it up here when it helps, since everyone in the room will read what you say:
                """)
                lines += chat.map { line($0, speaker: $0.role == .assistant ? "You" : userName) }
            }
        }

        let rooms = roomsOnly
            .filter { $0.id != roomID && $0.memberIDs.contains(agent.id) }
            .compactMap { room -> (Room, ArraySlice<ChatMessage>)? in
                let recent = recallable(room.messages)
                return recent.isEmpty ? nil : (room, recent)
            }
            .sorted { ($0.1.last?.createdAt ?? .distantPast) > ($1.1.last?.createdAt ?? .distantPast) }
            .prefix(Self.recallRooms)
        for (room, recent) in rooms {
            lines.append("The room \"\(room.name)\", which you are in, most recent last:")
            lines += recent.map { message in
                let speaker = message.author == agent.id
                    ? "You"
                    : message.author.flatMap { self.agent($0)?.name } ?? userName
                return line(message, speaker: speaker)
            }
        }

        if lines.count > 1 {
            lines.append("""
            When \(userName) refers to an earlier conversation ("yesterday", "in private", "in the \
            room"), answer from these lines and say when it was. If it is not here, say you do not see it.
            """)
        }
        return lines.joined(separator: "\n")
    }

    private static let longDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "EEEE d MMMM yyyy, HH:mm"
        return formatter
    }()

    private static let shortDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = "EEE d MMM HH:mm"
        return formatter
    }()

    func useMemory(_ call: ToolCall, as agent: Agent) -> String {
        struct Arguments: Decodable {
            let fact: String
            let cue: String?
            let shareWithCrew: Bool?
            enum CodingKeys: String, CodingKey {
                case fact
                case cue
                case shareWithCrew = "share_with_crew"
            }
        }
        guard let arguments = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)),
              !arguments.fact.trimmingCharacters(in: .whitespaces).isEmpty
        else { return "Say the fact in `fact`." }

        if call.name == "remember" {
            let stored = Self.formattedMemory(fact: arguments.fact, cue: arguments.cue)
            let shared = arguments.shareWithCrew == true
            addMemory(stored, owner: shared ? nil : agent.id)
            addCard(Activity(
                kind: .remember, subject: stored, status: .done, output: shared ? "Shared with the crew" : nil
            ), to: agent.id)
            return shared ? "Remembered, and the whole crew knows it now." : "Remembered."
        }

        // forget: the closest of this teammate's or the crew's memories.
        let candidates = rest.memories.filter { ($0.ownerID == agent.id && $0.roomID == nil) || $0.isShared }
        let needle = arguments.fact.lowercased()
        guard let match = candidates.first(where: { $0.text.lowercased() == needle })
            ?? candidates.first(where: { $0.text.lowercased().contains(needle) || needle.contains($0.text.lowercased()) })
        else { return "Nothing like that in memory." }
        deleteMemory(match.id)
        addCard(Activity(
            kind: .forget, subject: match.text, status: .done
        ), to: agent.id)
        return "Forgot: \(match.text)"
    }

    /// Handles `remember` / `forget` inside a room: saves to the room's shared memory by default,
    /// or to the whole crew when `share_with_crew` is true. Returns a quiet activity for the thread.
    @discardableResult
    func useRoomMemory(_ call: ToolCall, as agent: Agent, in roomID: UUID) -> Activity? {
        struct Arguments: Decodable {
            let fact: String
            let cue: String?
            let shareWithCrew: Bool?
            enum CodingKeys: String, CodingKey {
                case fact
                case cue
                case shareWithCrew = "share_with_crew"
            }
        }
        guard let arguments = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)),
              !arguments.fact.trimmingCharacters(in: .whitespaces).isEmpty
        else { return nil }

        if call.name == "remember" {
            let stored = Self.formattedMemory(fact: arguments.fact, cue: arguments.cue)
            let shared = arguments.shareWithCrew == true
            addMemory(stored, owner: nil, roomID: shared ? nil : roomID)
            return Activity(
                kind: .remember,
                subject: stored,
                status: .done,
                output: shared ? "Shared with the crew" : "Room memory"
            )
        }

        let candidates = rest.memories.filter { $0.roomID == roomID || $0.isShared }
        let needle = arguments.fact.lowercased()
        guard let match = candidates.first(where: { $0.text.lowercased() == needle })
            ?? candidates.first(where: { $0.text.lowercased().contains(needle) || needle.contains($0.text.lowercased()) })
        else { return nil }
        deleteMemory(match.id)
        return Activity(kind: .forget, subject: match.text, status: .done)
    }

    /// Formats a remembered lesson with an optional cue ("When <cue>: <fact>") so future turns
    /// know exactly when the lesson applies.
    static func formattedMemory(fact: String, cue: String?) -> String {
        let trimmedFact = fact.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let rawCue = cue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawCue.isEmpty,
              !trimmedFact.lowercased().hasPrefix("when ")
        else { return trimmedFact }
        let normalizedCue = rawCue.lowercased().hasPrefix("when ") ? rawCue : "When \(rawCue)"
        return "\(normalizedCue): \(trimmedFact)"
    }

    static let memoryTools: [ToolSpec] = [
        ToolSpec(
            name: "remember",
            description: "Keep one short fact or reusable lesson for future conversations: a preference, a decision, a correction, or how the person likes work done.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "fact": .object([
                        "type": .string("string"),
                        "description": .string("One sentence that will still make sense months from now."),
                    ]),
                    "cue": .object([
                        "type": .string("string"),
                        "description": .string("Optional trigger saying when this lesson applies (e.g. 'when running Swift tests' or 'when rendering vertical videos')."),
                    ]),
                    "share_with_crew": .object([
                        "type": .string("boolean"),
                        "description": .string("True only when every teammate should know it. This saves it to the memory they all read; it sends nobody a message. To tell a room, use post_in_room."),
                    ]),
                ]),
                "required": .array([.string("fact")]),
            ])
        ),
        ToolSpec(
            name: "forget",
            description: "Drop a remembered fact that is no longer true.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "fact": .object(["type": .string("string"), "description": .string("The fact, or enough of it to find it.")]),
                ]),
                "required": .array([.string("fact")]),
            ])
        ),
    ]
}
