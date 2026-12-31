import Foundation

/// A job a teammate repeats without being asked again.
public struct Routine: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var agentID: UUID
    public var title: String
    /// What the teammate is asked each time, as if the person had typed it.
    public var instructions: String
    public var schedule: Schedule
    public var enabled: Bool
    public var nextRun: Date
    public var lastRun: Date?
    /// The result is spoken when the run finishes, as well as shown.
    public var aloud: Bool
    /// For a one-off wake-up: when the teammate set it.
    public var setAt: Date?
    /// The last run found nothing to report, so it left no trace in the chat (ADR 0053).
    public var lastRunQuiet: Bool
    /// Rehearsal mode: the routine only reads and reports what it would have done without changing
    /// anything until the person clicks "Let it act" (ADR 0056).
    public var dryRun: Bool
    /// Set when the routine also has a local webhook that runs it now (ADR 0069). The secret part
    /// of the address is in the Keychain, under this id; only the id is stored.
    public var webhookID: UUID?
    /// The server it belongs to, or nil for this Mac. It runs there and nowhere else, so one that is in two
    /// files does not run twice (ADR 0078).
    public internal(set) var owner: UUID?

    public init(
        id: UUID = UUID(),
        agentID: UUID,
        title: String,
        instructions: String,
        schedule: Schedule,
        enabled: Bool = true,
        nextRun: Date,
        lastRun: Date? = nil,
        aloud: Bool = false,
        dryRun: Bool = false,
        webhookID: UUID? = nil
    ) {
        self.id = id
        self.agentID = agentID
        self.title = title
        self.instructions = instructions
        self.schedule = schedule
        self.enabled = enabled
        self.nextRun = nextRun
        self.lastRun = lastRun
        self.aloud = aloud
        lastRunQuiet = false
        self.dryRun = dryRun
        self.webhookID = webhookID
    }

    /// True when the routine's instructions ask it to draft, send, edit, write, run commands,
    /// book, or otherwise change something — so its first runs start in dry run (ADR 0056).
    public static func looksLikeItActs(_ instructions: String) -> Bool {
        let lower = instructions.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX")).lowercased()
        let actionPattern = #"\b(draft|send|email|mail|reply|edit|write|save|create|delete|remove|update|post|publish|commit|push|deploy|run|execute|book|cancel|pay|charge|schedule|modify|fix|enviar|escribir|editar|borrar|crear|publicar|ejecutar|reservar)\b"#
        return lower.range(of: actionPattern, options: .regularExpression) != nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, agentID, title, instructions, schedule, enabled, nextRun, lastRun, aloud, setAt, lastRunQuiet, dryRun, webhookID, owner
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        agentID = try container.decode(UUID.self, forKey: .agentID)
        title = try container.decode(String.self, forKey: .title)
        instructions = try container.decode(String.self, forKey: .instructions)
        schedule = try container.decode(Schedule.self, forKey: .schedule)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        nextRun = try container.decode(Date.self, forKey: .nextRun)
        lastRun = try container.decodeIfPresent(Date.self, forKey: .lastRun)
        aloud = try container.decodeIfPresent(Bool.self, forKey: .aloud) ?? false
        setAt = try container.decodeIfPresent(Date.self, forKey: .setAt)
        lastRunQuiet = try container.decodeIfPresent(Bool.self, forKey: .lastRunQuiet) ?? false
        dryRun = try container.decodeIfPresent(Bool.self, forKey: .dryRun) ?? false
        webhookID = try container.decodeIfPresent(UUID.self, forKey: .webhookID)
        owner = try container.decodeIfPresent(UUID.self, forKey: .owner)
    }
}

/// When a routine runs: at a time of day on chosen weekdays, every few hours, or once, when a
/// teammate sets itself to come back to something.
public struct Schedule: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case daily, interval, once }

    public var kind: Kind
    public var hour: Int
    public var minute: Int
    /// Calendar weekdays, 1 = Sunday … 7 = Saturday. Empty means every day.
    public var weekdays: Set<Int>
    public var everyHours: Int
    /// For a repeat shorter than an hour, or not a whole number of hours; `everyHours` otherwise.
    public var everyMinutes: Int?

    public static let workdays: Set<Int> = [2, 3, 4, 5, 6]

    public static func daily(hour: Int, minute: Int = 0, weekdays: Set<Int> = []) -> Schedule {
        Schedule(kind: .daily, hour: hour, minute: minute, weekdays: weekdays, everyHours: 24)
    }

    public static func every(hours: Int) -> Schedule {
        Schedule(kind: .interval, hour: 0, minute: 0, weekdays: [], everyHours: max(1, hours))
    }

    /// The fewest minutes between two runs: each run is a call to a model.
    public static let shortestMinutes = 5

    public static func every(minutes: Int) -> Schedule {
        let minutes = max(shortestMinutes, minutes)
        guard minutes % 60 != 0 else { return every(hours: minutes / 60) }
        var schedule = every(hours: 1)
        schedule.everyMinutes = minutes
        return schedule
    }

    /// Minutes between runs of an interval schedule.
    public var intervalMinutes: Int {
        get { everyMinutes ?? everyHours * 60 }
        set { self = .every(minutes: newValue) }
    }

    /// Runs once at the routine's `nextRun`, then the routine is gone.
    public static let once = Schedule(kind: .once, hour: 0, minute: 0, weekdays: [], everyHours: 0)

    /// The first run strictly after `date`.
    public func next(after date: Date, calendar: Calendar = .autoupdatingCurrent) -> Date {
        switch kind {
        case .once:
            return .distantFuture
        case .interval:
            return date.addingTimeInterval(TimeInterval(intervalMinutes) * 60)
        case .daily:
            let start = calendar.startOfDay(for: date)
            for offset in 0...7 {
                guard let day = calendar.date(byAdding: .day, value: offset, to: start),
                      let candidate = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)
                else { continue }
                let weekday = calendar.component(.weekday, from: candidate)
                if candidate > date, weekdays.isEmpty || weekdays.contains(weekday) {
                    return candidate
                }
            }
            return date.addingTimeInterval(86_400)
        }
    }

    /// "Weekdays at 08:00", "Mondays at 09:00", "Mon and Thu at 09:00", "Every 3 hours".
    public var summary: String {
        switch kind {
        case .once:
            return "Once"
        case .interval:
            if let everyMinutes { return "Every \(everyMinutes) minutes" }
            return everyHours == 1 ? "Every hour" : "Every \(everyHours) hours"
        case .daily:
            let time = String(format: "%02d:%02d", hour, minute)
            let days: String
            if weekdays.isEmpty || weekdays.count == 7 {
                days = "Every day"
            } else if weekdays == Self.workdays {
                days = "Weekdays"
            } else if weekdays == [1, 7] {
                days = "Weekends"
            } else {
                let names = weekdays.sorted { Self.mondayFirst($0) < Self.mondayFirst($1) }.map { Self.shortNames[$0 - 1] }
                days = names.count == 1 ? "\(Self.dayNames[weekdays.first! - 1])s" : names.inWords
            }
            return "\(days) at \(time)"
        }
    }

    static let shortNames = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    static let dayNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]

    /// Sorts Monday first, the way people read a week.
    static func mondayFirst(_ weekday: Int) -> Int { (weekday + 5) % 7 }

    /// Understands what a model sends: "weekdays", "weekends", "every day", or names like "mon".
    public static func weekdays(from words: [String]) -> Set<Int> {
        var result: Set<Int> = []
        for word in words.map({ $0.lowercased().trimmingCharacters(in: .whitespaces) }) {
            switch word {
            case "weekdays", "workdays": result.formUnion(workdays)
            case "weekends", "weekend": result.formUnion([1, 7])
            case "every day", "daily", "everyday", "all": return []
            default:
                if let index = shortNames.firstIndex(where: { word.hasPrefix($0.lowercased()) }) {
                    result.insert(index + 1)
                }
            }
        }
        return result.count == 7 ? [] : result
    }
}

extension [String] {
    /// "A, B and C". The interface is in English whatever the Mac's language is.
    public var inWords: String { formatted(.list(type: .and).locale(Locale(identifier: "en_GB"))) }
}
