import Foundation

/// What one answer cost, as the provider counted it.
public struct TokenUsage: Codable, Equatable, Sendable {
    /// Tokens sent, cached ones included.
    public var input: Int
    public var output: Int
    /// Of the input, how much the provider served from its cache (billed far lower).
    public var cached: Int
    /// Of the output, how much went to reasoning before the answer.
    public var reasoning: Int

    public init(input: Int = 0, output: Int = 0, cached: Int = 0, reasoning: Int = 0) {
        self.input = input
        self.output = output
        self.cached = cached
        self.reasoning = reasoning
    }

    public var total: Int { input + output }

    public static func + (lhs: TokenUsage, rhs: TokenUsage) -> TokenUsage {
        TokenUsage(input: lhs.input + rhs.input, output: lhs.output + rhs.output,
                   cached: lhs.cached + rhs.cached, reasoning: lhs.reasoning + rhs.reasoning)
    }
}

/// Where a request's input went: the teammate's instructions and memory, the tools it was
/// offered, the conversation, and what its tools gave back. Measured on the text Muster sends
/// (four characters a token), then scaled to the provider's own count.
public struct PromptMakeup: Codable, Equatable, Sendable {
    public var instructions: Int
    public var tools: Int
    public var conversation: Int
    public var toolResults: Int

    public init(instructions: Int = 0, tools: Int = 0, conversation: Int = 0, toolResults: Int = 0) {
        self.instructions = instructions
        self.tools = tools
        self.conversation = conversation
        self.toolResults = toolResults
    }

    var sum: Int { instructions + tools + conversation + toolResults }

    public static func measure(turns: [ChatTurn], tools: [ToolSpec]) -> PromptMakeup {
        var makeup = PromptMakeup()
        for turn in turns {
            let characters = (turn.content ?? "").count + turn.toolCalls.reduce(0) { $0 + $1.arguments.count + $1.name.count }
            switch turn.role {
            case .system: makeup.instructions += characters
            case .tool: makeup.toolResults += characters
            case .user, .assistant: makeup.conversation += characters
            }
        }
        let encoder = JSONEncoder()
        for tool in tools {
            makeup.tools += tool.name.count + tool.description.count
                + ((try? encoder.encode(tool.parameters))?.count ?? 0)
        }
        return PromptMakeup(instructions: makeup.instructions / 4, tools: makeup.tools / 4,
                            conversation: makeup.conversation / 4, toolResults: makeup.toolResults / 4)
    }

    /// The same shares, adding up to `total`.
    public func scaled(to total: Int) -> PromptMakeup {
        guard sum > 0 else { return PromptMakeup(conversation: total) }
        let factor = Double(total) / Double(sum)
        var scaled = PromptMakeup(
            instructions: Int((Double(instructions) * factor).rounded(.down)),
            tools: Int((Double(tools) * factor).rounded(.down)),
            conversation: Int((Double(conversation) * factor).rounded(.down)),
            toolResults: Int((Double(toolResults) * factor).rounded(.down))
        )
        // What rounding dropped goes to the largest part.
        let rest = total - scaled.sum
        if rest > 0 {
            let largest = max(scaled.instructions, scaled.tools, scaled.conversation, scaled.toolResults)
            if scaled.conversation == largest { scaled.conversation += rest }
            else if scaled.toolResults == largest { scaled.toolResults += rest }
            else if scaled.instructions == largest { scaled.instructions += rest }
            else { scaled.tools += rest }
        }
        return scaled
    }

    public static func + (lhs: PromptMakeup, rhs: PromptMakeup) -> PromptMakeup {
        PromptMakeup(instructions: lhs.instructions + rhs.instructions, tools: lhs.tools + rhs.tools,
                     conversation: lhs.conversation + rhs.conversation, toolResults: lhs.toolResults + rhs.toolResults)
    }
}

/// What kind of work a request was.
public enum UsageKind: String, Codable, CaseIterable, Sendable {
    case chat, room, handoff, routine

    public var title: String {
        switch self {
        case .chat: "Chats"
        case .room: "Rooms"
        case .handoff: "Handoffs"
        case .routine: "Routines"
        }
    }
}

/// One day of one teammate on one brain doing one kind of work.
public struct UsageEntry: Codable, Equatable, Sendable {
    public var day: Date
    public var agentID: UUID
    public var providerID: UUID
    public var model: String
    public var kind: UsageKind
    public var usage: TokenUsage
    public var makeup: PromptMakeup
    public var requests: Int
}

/// Every answer's count, added up by day, teammate, brain and kind. Kept in the state file,
/// a few hundred rows at most; never what was said.
public struct UsageLedger: Codable, Equatable, Sendable {
    public private(set) var entries: [UsageEntry] = []

    public init() {}

    public mutating func add(
        _ usage: TokenUsage, makeup: PromptMakeup, agentID: UUID, providerID: UUID, model: String,
        kind: UsageKind, at date: Date, calendar: Calendar = .current
    ) {
        let day = calendar.startOfDay(for: date)
        let scaled = makeup.scaled(to: usage.input)
        if let index = entries.firstIndex(where: {
            $0.day == day && $0.agentID == agentID && $0.providerID == providerID && $0.model == model && $0.kind == kind
        }) {
            entries[index].usage = entries[index].usage + usage
            entries[index].makeup = entries[index].makeup + scaled
            entries[index].requests += 1
        } else {
            entries.append(UsageEntry(day: day, agentID: agentID, providerID: providerID, model: model,
                                      kind: kind, usage: usage, makeup: scaled, requests: 1))
        }
    }

    public mutating func prune(keepingDays days: Int, now: Date, calendar: Calendar = .current) {
        guard let cutoff = calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: now)) else { return }
        entries.removeAll { $0.day < cutoff }
    }

    public struct Summary: Equatable, Sendable {
        public var usage = TokenUsage()
        public var makeup = PromptMakeup()
        public var requests = 0
    }

    public func entries(since: Date) -> [UsageEntry] { entries.filter { $0.day >= since } }

    public func total(since: Date) -> Summary {
        entries(since: since).reduce(into: Summary()) { sum, entry in
            sum.usage = sum.usage + entry.usage
            sum.makeup = sum.makeup + entry.makeup
            sum.requests += entry.requests
        }
    }
}
