import Foundation

/// Routines: what a teammate repeats, set by the person or by itself.
extension AppModel {
    // MARK: Routines

    public func routines(of agentID: UUID) -> [Routine] {
        rest.routines.filter { $0.agentID == agentID }
    }

    @discardableResult
    public func addRoutine(
        for agentID: UUID, title: String, instructions: String, schedule: Schedule, aloud: Bool = false, dryRun: Bool? = nil
    ) -> Routine {
        let cleanInstructions = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        let startsDryRun = dryRun ?? (schedule.kind != .once && Routine.looksLikeItActs(cleanInstructions))
        let routine = Routine(
            agentID: agentID,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            instructions: cleanInstructions,
            schedule: schedule,
            nextRun: schedule.next(after: clock()),
            aloud: aloud,
            dryRun: startsDryRun
        )
        state.routines.append(routine)
        save()
        return routine
    }

    /// Promotes a routine out of dry-run rehearsal mode so future runs can act (ADR 0056).
    public func promoteRoutineFromDryRun(_ id: UUID) {
        guard let index = rest.routines.firstIndex(where: { $0.id == id }) else { return }
        guard rest.routines[index].dryRun else { return }
        state.routines[index].dryRun = false
        save()
    }

    /// Saves edits. A new schedule, or switching it back on, counts from now.
    public func updateRoutine(_ routine: Routine) {
        guard let index = rest.routines.firstIndex(where: { $0.id == routine.id }) else { return }
        var updated = routine
        let before = rest.routines[index]
        if routine.schedule.kind != .once, before.schedule != routine.schedule || (!before.enabled && routine.enabled) {
            updated.nextRun = routine.schedule.next(after: clock())
        }
        state.routines[index] = updated
        save()
    }

    public func deleteRoutine(_ id: UUID) {
        state.routines.removeAll { $0.id == id }
        save()
    }

    /// Runs every enabled routine whose time has come, unless its teammate is busy (it waits for the
    /// next check). A routine missed while the app was closed runs once, not once per missed slot.
    @discardableResult
    public func runDueRoutines() -> [UUID] {
        let now = clock()
        var started: [UUID] = []
        for routine in rest.routines where routine.enabled && routine.nextRun <= now {
            guard !isStreaming(routine.agentID) else { continue }
            if run(routine, at: now) { started.append(routine.id) }
        }
        return started
    }

    /// Runs a routine right away, off schedule. Its next scheduled run is unchanged.
    public func runRoutineNow(_ id: UUID) {
        guard let routine = rest.routines.first(where: { $0.id == id }), !isStreaming(routine.agentID) else { return }
        _ = run(routine, at: clock(), reschedule: false)
    }

    /// Checks for due routines every 30 seconds while the app runs.
    public func startScheduler() {
        guard scheduler == nil else { return }
        runDueRoutines()
        scheduler = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                _ = self?.runDueRoutines()
                _ = self?.runDueBeats()
            }
        }
    }

    /// The teammate sets itself to return to something: a deploy to check, a reply to look for, a
    /// reminder the person asked for. It is a routine that runs once and is gone.
    private func comeBackLater(_ call: ToolCall, as agent: Agent) -> String {
        struct Arguments: Decodable {
            let minutes: Int?
            let at: String?
            let note: String?
        }
        guard let arguments = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)),
              let note = arguments.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty
        else { return "Say what you will do when you are back, in note." }
        let waiting = routines(of: agent.id).filter { $0.schedule.kind == .once }
        guard waiting.count < Self.maxComeBacks else {
            return "You already have \(waiting.count) wake-ups waiting; cancel one with cancel_routine first."
        }
        let now = clock()
        let when: Date
        if let at = arguments.at {
            let parts = at.split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2, (0..<24).contains(parts[0]), (0..<60).contains(parts[1]) else {
                return "Use at as HH:MM, 24-hour, local time."
            }
            when = Schedule.daily(hour: parts[0], minute: parts[1]).next(after: now)
        } else if let minutes = arguments.minutes {
            // At least a minute, at most a day: past that, a routine says it better.
            when = now.addingTimeInterval(TimeInterval(min(max(minutes, 1), 24 * 60)) * 60)
        } else {
            return "Give minutes from now or at as HH:MM."
        }
        let minutes = Int((when.timeIntervalSince(now) / 60).rounded())
        let title = minutes < 60 ? "Back after \(minutes) min"
            : "Back at \(when.formatted(date: .omitted, time: .shortened))"
        var routine = Routine(agentID: agent.id, title: title, instructions: note, schedule: .once, nextRun: when)
        routine.setAt = now
        state.routines.append(routine)
        save()
        addCard(Activity(
            kind: .schedule, subject: title, status: .done, output: note
        ), to: agent.id)
        let clockTime = when.formatted(date: .omitted, time: .shortened)
        return "Set: you will be woken at \(clockTime) with your note. Nothing else to do for it until then; it runs while Muster is open."
    }

    func useRoutines(_ call: ToolCall, as agent: Agent) -> String {
        struct Arguments: Decodable {
            let title: String?
            let instructions: String?
            let time: String?
            let days: [String]?
            let everyHours: Int?
            let everyMinutes: Int?
            let aloud: Bool?
            enum CodingKeys: String, CodingKey {
                case title, instructions, time, days, aloud
                case everyHours = "every_hours"
                case everyMinutes = "every_minutes"
            }
        }
        let arguments = (try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)))
            ?? Arguments(title: nil, instructions: nil, time: nil, days: nil, everyHours: nil, everyMinutes: nil, aloud: nil)
        let mine = routines(of: agent.id)

        switch call.name {
        case "list_routines":
            guard !mine.isEmpty else { return "You have no routines." }
            return mine.map {
                "\($0.title): \($0.schedule.summary)\($0.aloud ? ", read aloud" : "")\($0.enabled ? "" : " (paused)") — \($0.instructions)"
            }
                .joined(separator: "\n")

        case "cancel_routine":
            let needle = (arguments.title ?? "").lowercased()
            guard !needle.isEmpty,
                  let match = mine.first(where: { $0.title.lowercased() == needle })
                    ?? mine.first(where: { $0.title.lowercased().contains(needle) })
            else { return "No routine like that. Yours: \(mine.map(\.title).joined(separator: ", "))." }
            deleteRoutine(match.id)
            addCard(Activity(
                kind: .unschedule, subject: match.title, status: .done, output: match.schedule.summary
            ), to: agent.id)
            return "Cancelled \(match.title)."

        case "come_back_later":
            return comeBackLater(call, as: agent)

        default:
            guard let title = arguments.title, !title.trimmingCharacters(in: .whitespaces).isEmpty,
                  let instructions = arguments.instructions, !instructions.trimmingCharacters(in: .whitespaces).isEmpty
            else { return "A routine needs a title and instructions." }
            let schedule: Schedule
            if let minutes = arguments.everyMinutes, minutes > 0 {
                schedule = .every(minutes: minutes)
            } else if let hours = arguments.everyHours, hours > 0 {
                schedule = .every(hours: hours)
            } else {
                let parts = (arguments.time ?? "08:00").split(separator: ":").compactMap { Int($0) }
                guard let hour = parts.first, (0..<24).contains(hour) else { return "Use time as HH:MM, 24-hour." }
                let minute = parts.count > 1 ? min(max(parts[1], 0), 59) : 0
                schedule = .daily(hour: hour, minute: minute, weekdays: Schedule.weekdays(from: arguments.days ?? []))
            }
            let routine = addRoutine(
                for: agent.id, title: title, instructions: instructions, schedule: schedule, aloud: arguments.aloud ?? false
            )
            addCard(Activity(
                kind: .schedule, subject: routine.title, status: .done, output: schedule.summary
            ), to: agent.id)
            let heard = routine.aloud ? " It will be read aloud." : ""
            return "Scheduled \(routine.title): \(schedule.summary). It runs while Muster is open.\(heard)"
        }
    }
}
