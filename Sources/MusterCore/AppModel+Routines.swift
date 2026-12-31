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

    /// Only change the switch. A run or webhook edit may have updated the routine since it was drawn.
    public func setRoutineEnabled(_ enabled: Bool, for id: UUID) {
        guard var current = routine(id), current.enabled != enabled else { return }
        current.enabled = enabled
        updateRoutine(current)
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
        if let routine = rest.routines.first(where: { $0.id == id }) { forgetWebhook(of: routine) }
        state.routines.removeAll { $0.id == id }
        stopRoutineWebhooksIfUnused()
        save()
    }

    /// Runs every enabled routine whose time has come, unless its teammate is busy (it waits for the
    /// next check). A routine missed while the app was closed runs once, not once per missed slot.
    @discardableResult
    public func runDueRoutines() -> [UUID] {
        let now = clock()
        var started: [UUID] = []
        guard rest.server?.isHeld != true else { return [] }
        for routine in rest.routines where routine.enabled && routine.nextRun <= now && runsHere(routine) {
            guard !isStreaming(routine.agentID) else { continue }
            if run(routine, at: now) { started.append(routine.id) }
        }
        return started
    }

    /// Each routine has one place that runs it: this Mac, or the server it belongs to.
    func runsHere(_ routine: Routine) -> Bool { routine.owner == rest.server?.id }

    /// Runs a routine right away, off schedule. Its next scheduled run is unchanged.
    public func runRoutineNow(_ id: UUID) {
        guard let routine = rest.routines.first(where: { $0.id == id }), !isStreaming(routine.agentID), runsHere(routine) else { return }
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
        // Lets macOS wake Muster along with something else instead of on its own.
        scheduler?.tolerance = 5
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

    func noteRoutineChange(_ change: Activity.RoutineChange, routine: Routine) {
        var activity = Activity(kind: .schedule, subject: routine.title, status: .done,
                                output: routine.schedule.summary + (routine.dryRun ? " · Dry run" : ""))
        activity.routineChange = change
        addCard(activity, to: routine.agentID)
    }

    private struct RoutineArguments: Decodable {
        let id: UUID?
        let title: String?
        let instructions: String?
        let time: String?
        let days: [String]?
        let everyHours: Int?
        let everyMinutes: Int?
        let aloud: Bool?
        let enabled: Bool?
        enum CodingKeys: String, CodingKey {
            case id, title, instructions, time, days, aloud, enabled
            case everyHours = "every_hours"
            case everyMinutes = "every_minutes"
        }

        func schedule(previous: Schedule? = nil) -> Schedule? {
            guard time != nil || days != nil || everyMinutes != nil || everyHours != nil else {
                return previous ?? .daily(hour: 8)
            }
            guard previous?.kind != .once else { return nil }
            if let minutes = everyMinutes {
                guard everyHours == nil, time == nil, days == nil, (1...525600).contains(minutes) else { return nil }
                return .every(minutes: minutes)
            }
            if let hours = everyHours {
                guard time == nil, days == nil, (1...8760).contains(hours) else { return nil }
                return .every(hours: hours)
            }
            let prior = previous?.kind == .daily ? previous : nil
            let raw = time ?? "\(prior?.hour ?? 8):\(prior?.minute ?? 0)"
            let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]),
                  (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
            if let days {
                let allowed = (Schedule.shortNames + Schedule.dayNames).map { $0.lowercased() }
                    + ["weekdays", "workdays", "weekends", "weekend", "every day", "everyday", "daily", "all"]
                guard days.allSatisfy({ allowed.contains($0.lowercased().trimmingCharacters(in: .whitespaces)) }) else { return nil }
            }
            return .daily(hour: hour, minute: minute, weekdays: days.map(Schedule.weekdays(from:)) ?? prior?.weekdays ?? [])
        }
    }

    func useRoutines(_ call: ToolCall, as agent: Agent) -> String {
        let result = applyRoutineCall(call, as: agent)
        if result.hasPrefix("Error:"), call.name == "schedule_routine" {
            routineProposals[agent.id]?.invalid = true
        }
        return result
    }

    private func applyRoutineCall(_ call: ToolCall, as agent: Agent) -> String {
        let mine = routines(of: agent.id)
        if call.name == "list_routines" {
            guard !mine.isEmpty else { return "You have no routines." }
            return mine.map {
                "[\($0.id)] \($0.title): \($0.schedule.summary)\($0.aloud ? ", read aloud" : "")\($0.enabled ? "" : " (paused)")\($0.dryRun ? " (dry run)" : "") — \($0.instructions)"
            }.joined(separator: "\n")
        }
        if routineProposals[agent.id] != nil && call.name != "schedule_routine" {
            return "Error: only propose new recurring schedules during a takeover."
        }
        if call.name == "come_back_later" { return comeBackLater(call, as: agent) }
        guard let args = try? JSONDecoder().decode(RoutineArguments.self, from: Data(call.arguments.utf8)) else {
            return "Error: invalid routine fields."
        }
        let title = args.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let instructions = args.instructions?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch call.name {
        case "cancel_routine":
            let matches: [Routine]
            if let id = args.id {
                matches = mine.filter { $0.id == id }
            } else if let title, !title.isEmpty {
                let exact = mine.filter { $0.title.localizedCaseInsensitiveCompare(title) == .orderedSame }
                matches = exact.isEmpty ? mine.filter { $0.title.localizedCaseInsensitiveContains(title) } : exact
            } else { return "Error: specify a routine ID or title." }
            guard matches.count == 1, let match = matches.first else {
                return "Error: no unique match. Use list_routines and pass the exact ID."
            }
            deleteRoutine(match.id)
            addCard(Activity(kind: .unschedule, subject: match.title, status: .done, output: match.schedule.summary), to: agent.id)
            return "Cancelled \(match.title)."

        case "update_routine":
            guard let id = args.id, let current = mine.first(where: { $0.id == id }) else {
                return "Error: use an ID from your own list_routines."
            }
            guard let schedule = args.schedule(previous: current.schedule), title != "", instructions != "" else {
                return "Error: invalid edit. Use HH:MM and valid days or one interval. Wake-up times are fixed."
            }
            var updated = current
            updated.schedule = schedule
            if let title { updated.title = title }
            if let instructions, instructions != current.instructions {
                updated.instructions = instructions
                updated.dryRun = current.dryRun || Routine.looksLikeItActs(instructions)
            }
            if let enabled = args.enabled { updated.enabled = enabled }
            if let aloud = args.aloud { updated.aloud = aloud }
            guard updated != current else { return "Unchanged: \(current.title)." }
            updateRoutine(updated)
            let change: Activity.RoutineChange = updated.enabled == current.enabled ? .edited : updated.enabled ? .resumed : .paused
            noteRoutineChange(change, routine: updated)
            return "\(change.rawValue.capitalized) \(updated.title): \(schedule.summary)\(updated.dryRun ? " · Dry run" : "")."

        case "schedule_routine":
            guard let title, !title.isEmpty, let instructions, !instructions.isEmpty,
                  let schedule = args.schedule() else {
                return "Error: supply a title, instructions and a valid daily time or interval."
            }
            if routineProposals[agent.id] != nil {
                let item = Routine(agentID: agent.id, title: title, instructions: instructions,
                                   schedule: schedule, nextRun: .distantFuture, aloud: args.aloud ?? false,
                                   dryRun: Routine.looksLikeItActs(instructions))
                if let result = routineProposals[agent.id]?.stage(item) { return result }
            }
            let item = addRoutine(for: agent.id, title: title, instructions: instructions, schedule: schedule, aloud: args.aloud ?? false)
            noteRoutineChange(.scheduled, routine: item)
            let heard = item.aloud ? " It will be read aloud." : ""
            return "Scheduled \(item.title): \(schedule.summary). It runs while Muster is open.\(heard)\(item.dryRun ? " Dry run." : "")"
        default:
            return "Error: unknown routine action."
        }
    }
}
