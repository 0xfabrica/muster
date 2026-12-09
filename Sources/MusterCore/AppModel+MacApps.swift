import Foundation

/// Calendar, Reminders and Contacts through Apple's frameworks, and the tools that use them (ADR
/// 0017).
extension AppModel {
    // MARK: Mac apps

    /// Switches a Mac app on for the crew, asking macOS first; it stays off when macOS says no.
    @discardableResult
    public func setMacApp(_ app: MacApp, on: Bool) async -> Bool {
        if on, macAppsBridge.access(app) != .allowed {
            _ = await macAppsBridge.requestAccess(app)
        }
        macAppAccess[app] = macAppsBridge.access(app)
        let allowed = macAppAccess[app] == .allowed
        state.macApps.removeAll { $0 == app }
        if on, allowed { state.macApps.append(app) }
        save()
        return !on || allowed
    }

    /// Switched on in Settings and allowed by macOS.
    public func isMacAppOn(_ app: MacApp) -> Bool {
        rest.macApps.contains(app) && macAppAccess[app] == .allowed
    }

    var macAppNote: String? {
        let apps = MacApp.allCases.filter(isMacAppOn)
        guard !apps.isEmpty else { return nil }
        let zone = TimeZone.current.identifier
        return """
        You can use \(Self.englishList(apps.map(\.name))) on \(userName)'s Mac. \
        Reading is free; adding anything shows \(userName) a card first. Write dates in local time \
        (\(zone)) like 2026-11-04T10:00, or 2026-11-04 for a whole day.
        """
    }

    /// "Calendar", "Calendar and Reminders", "Calendar, Reminders and Contacts". The prompt is
    /// English, so the list is too, whatever language the Mac is set to.
    static func englishList(_ names: [String]) -> String {
        switch names.count {
        case 0: ""
        case 1: names[0]
        case 2: "\(names[0]) and \(names[1])"
        default: names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "")
        }
    }

    var macAppTools: [ToolSpec] {
        func spec(
            _ name: String, _ description: String, _ properties: [String: (String, String)],
            required: [String], mayRunInParallel: Bool = false
        ) -> ToolSpec {
            ToolSpec(name: name, description: description, parameters: .object([
                "type": .string("object"),
                "properties": .object(properties.mapValues { type, about in
                    .object(["type": .string(type), "description": .string(about)])
                }),
                "required": .array(required.map(JSONValue.string)),
            ]), mayRunInParallel: mayRunInParallel)
        }
        var tools: [ToolSpec] = []
        if isMacAppOn(.calendar) {
            tools.append(spec("calendar_events", "List events in the person's calendars between two dates.", [
                "from": ("string", "Start, e.g. 2026-11-04. Defaults to today."),
                "to": ("string", "End, e.g. 2026-11-11. Defaults to a week after the start."),
            ], required: [], mayRunInParallel: true))
            tools.append(spec("add_calendar_event", "Add an event to the default calendar, after the person approves.", [
                "title": ("string", "What it is."),
                "start": ("string", "When it starts, e.g. 2026-11-04T10:00, or a day for an all-day event."),
                "end": ("string", "When it ends; an hour after the start if left out."),
                "location": ("string", "Where, if anywhere."),
                "notes": ("string", "Anything else to keep with it."),
            ], required: ["title", "start"]))
        }
        if isMacAppOn(.reminders) {
            tools.append(spec("list_reminders", "List the person's reminders, open ones unless asked for done ones too.", [
                "include_done": ("boolean", "Include completed reminders."),
            ], required: [], mayRunInParallel: true))
            tools.append(spec("add_reminder", "Add a reminder, after the person approves.", [
                "title": ("string", "What to remember."),
                "due": ("string", "When, e.g. 2026-11-04T09:00, if it has a time."),
                "list": ("string", "Which list; the default one if left out."),
            ], required: ["title"]))
        }
        if isMacAppOn(.contacts) {
            tools.append(spec("find_contact", "Find people in the person's contacts by name, with their emails and phones.", [
                "query": ("string", "A name or part of one."),
            ], required: ["query"], mayRunInParallel: true))
        }
        return tools
    }

    func useMacApp(_ call: ToolCall, as agent: Agent) async -> String {
        struct Arguments: Decodable {
            let from: String?, to: String?, title: String?, start: String?, end: String?
            let location: String?, notes: String?, include_done: Bool?, due: String?, list: String?, query: String?
        }
        guard let arguments = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)) else {
            return "The arguments were not valid JSON."
        }
        let app: MacApp = switch call.name {
        case "calendar_events", "add_calendar_event": .calendar
        case "list_reminders", "add_reminder": .reminders
        default: .contacts
        }
        guard isMacAppOn(app) else { return "\(app.name) is off. Ask \(userName) to switch it on in Settings ▸ Mac Apps." }

        let readable = MacAppDates.readable
        let subject: String
        var pending: (() async throws -> String)?
        // The calendar range: from today for a week unless the teammate says otherwise. A date
        // without a time as the end means through that whole day.
        let rangeStart = arguments.from.flatMap { MacAppDates.parse($0) } ?? Calendar.current.startOfDay(for: clock())
        let rangeEnd = arguments.to.flatMap { MacAppDates.parse($0) }.map { arguments.to?.count == 10 ? $0.addingTimeInterval(86_400) : $0 }
            ?? rangeStart.addingTimeInterval(7 * 86_400)
        switch call.name {
        case "add_calendar_event":
            guard let title = arguments.title, let startText = arguments.start, let start = MacAppDates.parse(startText) else {
                return "add_calendar_event needs a title and a start like 2026-11-04T10:00."
            }
            let allDay = startText.count == 10
            let end = arguments.end.flatMap { MacAppDates.parse($0) }
                ?? (allDay ? Calendar.current.date(byAdding: .day, value: 1, to: start)! : start.addingTimeInterval(3600))
            let event = CalendarEvent(title: title, start: start, end: end, isAllDay: allDay, location: arguments.location)
            subject = "Add “\(title)” on \(readable(start, !allDay, .current))"
            pending = { [macAppsBridge] in
                try await macAppsBridge.addEvent(event, notes: arguments.notes)
                return "Added “\(title)” to the calendar."
            }
        case "add_reminder":
            guard let title = arguments.title else { return "add_reminder needs a title." }
            let due = arguments.due.flatMap { MacAppDates.parse($0) }
            subject = "Add the reminder “\(title)”" + (due.map { " for \(readable($0, true, .current))" } ?? "")
            pending = { [macAppsBridge] in
                try await macAppsBridge.addReminder(ReminderItem(title: title, due: due, list: arguments.list ?? ""))
                return "Added the reminder “\(title)”."
            }
        case "calendar_events":
            subject = "Looked at events, \(readable(rangeStart, false, .current)) to \(readable(rangeEnd.addingTimeInterval(-1), false, .current))"
        case "list_reminders":
            subject = (arguments.include_done ?? false) ? "Looked at all reminders" : "Looked at open reminders"
        default:
            guard let query = arguments.query, !query.trimmingCharacters(in: .whitespaces).isEmpty else {
                return "find_contact needs a name."
            }
            subject = "Looked up “\(query)”"
        }

        guard let card = await showCard(Activity(
            kind: .macApp, subject: subject, app: app.name,
            arguments: pending == nil ? nil : Self.readableArguments(call.arguments)
        ), to: agent.id, asking: pending != nil) else { return saidNo }

        do {
            let output: String
            if let pending {
                output = try await pending()
            } else {
                output = try await readMacApp(
                    call.name, from: rangeStart, to: rangeEnd, includeDone: arguments.include_done ?? false, query: arguments.query ?? ""
                )
            }
            settle(card.id, of: agent.id, .done, output: output)
            return output
        } catch {
            settle(card.id, of: agent.id, .failed, output: error.localizedDescription)
            return "Failed: \(error.localizedDescription)"
        }
    }

    /// What a reading tool returns: one line per event, reminder or person.
    private func readMacApp(_ name: String, from start: Date, to end: Date, includeDone: Bool, query: String) async throws -> String {
        let readable = MacAppDates.readable
        switch name {
        case "calendar_events":
            let events = try await macAppsBridge.events(from: start, to: end).sorted { $0.start < $1.start }
            guard !events.isEmpty else { return "No events." }
            return events.prefix(100).map { event in
                let when = event.isAllDay
                    ? readable(event.start, false, .current) + " (all day)"
                    : readable(event.start, true, .current) + "–" + MacAppDates.readable(event.end, withTime: true).suffix(5)
                return "- \(when): \(event.title)" + (event.location.map { $0.isEmpty ? "" : " · \($0)" } ?? "")
                    + (event.calendar.isEmpty ? "" : " [\(event.calendar)]")
            }.joined(separator: "\n")
        case "list_reminders":
            let reminders = try await macAppsBridge.reminders(includeDone: includeDone)
            guard !reminders.isEmpty else { return "No reminders." }
            return reminders.prefix(100).map { reminder in
                "- \(reminder.isDone ? "[done] " : "")\(reminder.title)"
                    + (reminder.due.map { " · due \(readable($0, true, .current))" } ?? "")
                    + (reminder.list.isEmpty ? "" : " [\(reminder.list)]")
            }.joined(separator: "\n")
        default:
            let people = try await macAppsBridge.contacts(matching: query)
            guard !people.isEmpty else { return "Nobody by that name." }
            return people.map { person in
                var line = "- \(person.name)"
                if !person.organization.isEmpty { line += " (\(person.organization))" }
                if !person.emails.isEmpty { line += " · " + person.emails.joined(separator: ", ") }
                if !person.phones.isEmpty { line += " · " + person.phones.joined(separator: ", ") }
                return line
            }.joined(separator: "\n")
        }
    }

    static let gitTool = ToolSpec(
        name: "read_git",
        description: """
        Read the project's git state without asking: status (branch and changed files), diff \
        (working tree vs HEAD, or a branch/PR range like main...HEAD via ref), log (recent commits), \
        show (one commit's stat and patch), or branches.
        """,
        parameters: .object([
            "type": .string("object"),
            "properties": .object([
                "show": .object(["type": .string("string"), "enum": .array(Git.View.allCases.map { .string($0.rawValue) })]),
                "path": .object(["type": .string("string"), "description": .string("Limit it to a file or folder in the project.")]),
                "ref": .object(["type": .string("string"), "description": .string("Optional git ref or range, e.g. main...HEAD for a PR diff or a commit SHA for show.")]),
                "limit": .object(["type": .string("integer"), "description": .string("Number of commits for log, up to 100 (default 20).")]),
            ]),
            "required": .array([.string("show")]),
        ]),
        mayRunInParallel: true
    )

    /// Read-only code inspection tools shared by direct chats and code rooms.
    static func codeReadTools() -> [ToolSpec] {
        func object(_ properties: [String: (String, String)], required: [String]) -> JSONValue {
            .object([
                "type": .string("object"),
                "properties": .object(properties.mapValues { type, description in
                    .object(["type": .string(type), "description": .string(description)])
                }),
                "required": .array(required.map(JSONValue.string)),
            ])
        }
        let path = ("string", "File path inside your workspace.")
        return [
            ToolSpec(
                name: "list_files", description: "List a folder in your workspace.",
                parameters: object(["path": ("string", "Folder inside your workspace; empty for the top.")], required: []),
                mayRunInParallel: true
            ),
            ToolSpec(
                name: "find_files",
                description: "Find files recursively by glob pattern (e.g. *.swift or Sources/**/*View.swift). Skips hidden and generated folders.",
                parameters: object([
                    "pattern": ("string", "Glob pattern to match file names or paths; empty lists all files."),
                    "path": ("string", "Subfolder to search in; empty for the whole workspace."),
                    "limit": ("integer", "Maximum paths to return, up to 1000 (default 200)."),
                ], required: []),
                mayRunInParallel: true
            ),
            ToolSpec(
                name: "read_file",
                description: """
                Read a text file from your workspace. Each line comes with its number and a tab; the \
                numbers are not part of the file, so leave them out of edit_file's old_text. Read a \
                long file in slices with offset (first line, 1) and limit (lines, 400).
                """,
                parameters: object([
                    "path": path,
                    "offset": ("integer", "First line to show, counting from 1."),
                    "limit": ("integer", "How many lines to show, up to 400."),
                ], required: ["path"]),
                mayRunInParallel: true
            ),
            ToolSpec(
                name: "search_files",
                description: "Find lines matching a regex or plain-text pattern across your workspace as file:line: text. Skips hidden and generated folders.",
                parameters: object([
                    "pattern": ("string", "A regular expression or plain text; case does not matter."),
                    "path": ("string", "Folder to search in; empty for everything."),
                    "glob": ("string", "Optional file glob filter, e.g. *.swift or Sources/**/*.ts."),
                    "files_only": ("boolean", "Return only matching file paths without line contents."),
                    "context": ("integer", "Lines of surrounding context (0 to 5) around each match."),
                ], required: ["pattern"]),
                mayRunInParallel: true
            ),
        ]
    }

    static func workspaceTools(for agent: Agent) -> [ToolSpec] {
        func object(_ properties: [String: (String, String)], required: [String]) -> JSONValue {
            .object([
                "type": .string("object"),
                "properties": .object(properties.mapValues { type, description in
                    .object(["type": .string(type), "description": .string(description)])
                }),
                "required": .array(required.map(JSONValue.string)),
            ])
        }
        let reason = ("string", "One short sentence on why, shown to the person when you ask.")
        return codeReadTools() + [
            ToolSpec(
                name: "write_file", description: "Create or replace a text file in your workspace.",
                parameters: object([
                    "path": ("string", "File path inside your workspace, e.g. notes/offsite.md."),
                    "content": ("string", "The whole new content of the file."),
                ], required: ["path", "content"])
            ),
            ToolSpec(
                name: "edit_file",
                description: """
                Change part of a text file: old_text is replaced by new_text, or pass edits (an array \
                of {old_text, new_text}) to apply several edits to the same file atomically in one step. \
                Copy old_text exactly from the file, with enough lines around it to appear once.
                """,
                parameters: .object([
                    "type": .string("object"),
                    "properties": .object([
                        "path": .object(["type": .string("string"), "description": .string("File path inside your workspace.")]),
                        "old_text": .object(["type": .string("string"), "description": .string("The exact text to replace, as it is in the file now.")]),
                        "new_text": .object(["type": .string("string"), "description": .string("What goes in its place.")]),
                        "replace_all": .object(["type": .string("boolean"), "description": .string("Replace every place old_text appears, not just one.")]),
                        "edits": .object([
                            "type": .string("array"),
                            "description": .string("Optional list of sequential replacements applied atomically in one call."),
                            "items": .object([
                                "type": .string("object"),
                                "properties": .object([
                                    "old_text": .object(["type": .string("string")]),
                                    "new_text": .object(["type": .string("string")]),
                                    "replace_all": .object(["type": .string("boolean")]),
                                ]),
                                "required": .array([.string("old_text"), .string("new_text")]),
                            ]),
                        ]),
                    ]),
                    "required": .array([.string("path")]),
                ])
            ),
            ToolSpec(
                name: "run_command",
                description: agent.fullAccess
                    ? """
                      Run a zsh command in your workspace with full access to this Mac: no approval, and \
                      it can write anywhere you can. 60 seconds unless you set timeout. The result ends \
                      with [exit code: N]; output over 12,000 characters is saved for read_output. It \
                      starts in the workspace; read and search files with read_file, find_files and search_files instead.
                      """
                    : """
                      Run a zsh command in your workspace after the person approves it. It can read the \
                      system and use the network but only write inside your workspace. 60 seconds unless \
                      you set timeout. The result ends with [exit code: N]; output over 12,000 characters \
                      is saved for read_output. It starts in the workspace; read and search files with \
                      read_file, find_files and search_files instead.
                      """,
                parameters: object([
                    "command": ("string", "The command line."),
                    "reason": reason,
                    "timeout": ("integer", "Seconds to allow, up to 600, for builds and test runs."),
                    "background": ("boolean", "Start it and get a job id back at once, for dev servers, watchers and builds longer than a few minutes. Read it with job_output; it runs until it ends, you stop it with job_kill, or two hours pass. timeout does not apply."),
                ], required: ["command", "reason"])
            ),
            ToolSpec(
                name: "read_web",
                description: "Fetch a web page or API over http(s) and get its text.",
                parameters: object(["url": ("string", "Full http or https address."), "reason": reason], required: ["url"])
            ),
        ]
    }

    /// The plan a teammate writes for a job that takes more than a couple of steps (ADR 0033).
    static let planTool = ToolSpec(
        name: "update_plan",
        description: """
        Write or update your plan for a job that takes several steps. Send the whole list every \
        time; it replaces the last one. Mark a task in_progress before you start it and completed \
        the moment it is done. The person sees the plan as a card, and it stays in front of you at \
        every step. Keep each task to one short line.
        """,
        parameters: .object([
            "type": .string("object"),
            "properties": .object([
                "tasks": .object([
                    "type": .string("array"),
                    "description": .string("The whole plan, in order."),
                    "items": .object([
                        "type": .string("object"),
                        "properties": .object([
                            "text": .object([
                                "type": .string("string"),
                                "description": .string("One short step, like \"Run the tests\"."),
                            ]),
                            "status": .object([
                                "type": .string("string"),
                                "enum": .array([
                                    .string("pending"), .string("in_progress"), .string("completed"),
                                ]),
                                "description": .string("pending, in_progress or completed."),
                            ]),
                        ]),
                        "required": .array([.string("text"), .string("status")]),
                    ]),
                ]),
            ]),
            "required": .array([.string("tasks")]),
        ])
    )

    /// Reads back a tool result the harness saved because it was too long for the context.
    static let readOutputTool = ToolSpec(
        name: "read_output",
        description: """
        Read a long tool result that Muster saved for you. When a result was too long it says "The \
        whole output is saved as …": call this with that name. Read it in slices with offset (first \
        line, 1) and limit (lines, 200).
        """,
        parameters: .object([
            "type": .string("object"),
            "properties": .object([
                "name": .object([
                    "type": .string("string"),
                    "description": .string("The saved output's name, as the result showed it."),
                ]),
                "offset": .object([
                    "type": .string("integer"),
                    "description": .string("First line to show, counting from 1."),
                ]),
                "limit": .object([
                    "type": .string("integer"),
                    "description": .string("How many lines, up to 400."),
                ]),
            ]),
            "required": .array([.string("name")]),
        ]),
        mayRunInParallel: true
    )
}
