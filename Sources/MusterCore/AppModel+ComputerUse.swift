import Foundation

/// Computer use: looking at and operating other apps, a step at a time, each with its card (ADR
/// 0023 to 0025).
extension AppModel {
    // MARK: Computer use

    public var isComputerUseOn: Bool { rest.computerUse }

    public func setComputerUse(_ on: Bool) {
        state.computerUse = on
        save()
    }

    static let computerTools: [ToolSpec] = [
        ToolSpec(
            name: "list_open_apps",
            description: "List the apps open on the person's Mac, by name.",
            parameters: .object(["type": .string("object"), "properties": .object([:])])
        ),
        ToolSpec(
            name: "look_at_app",
            description: "Read what an open app shows: its front window's controls and text, as an outline with a ref like [e8] on each control you can act on. The person approves each app once per answer. Look again after every step: refs only work on the latest look.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "app": .object(["type": .string("string"), "description": .string("The app's name as list_open_apps gives it, e.g. Safari.")]),
                    "reason": .object(["type": .string("string"), "description": .string("Why you need to look, in a few words, for the person.")]),
                ]),
                "required": .array([.string("app")]),
            ])
        ),
        ToolSpec(
            name: "click_in_app",
            description: "Click a control from your latest look at the app. The person sees which control and approves each click.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "app": .object(["type": .string("string")]),
                    "ref": .object(["type": .string("string"), "description": .string("The control's ref from the look, e.g. e8.")]),
                    "reason": .object(["type": .string("string"), "description": .string("What the click is for, for the person.")]),
                ]),
                "required": .array([.string("app"), .string("ref")]),
            ])
        ),
        ToolSpec(
            name: "type_in_app",
            description: "Type text into a field from your latest look at the app, after the person approves. Never type passwords or card numbers: ask the person to do that themselves.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "app": .object(["type": .string("string")]),
                    "ref": .object(["type": .string("string"), "description": .string("The field's ref from the look, e.g. e2.")]),
                    "text": .object(["type": .string("string")]),
                    "reason": .object(["type": .string("string")]),
                ]),
                "required": .array([.string("app"), .string("ref"), .string("text")]),
            ])
        ),
        ToolSpec(
            name: "hand_over",
            description: "Hand an app to the person for something you must not see or type: a password, a card number, a code from their phone, a captcha. You wait until they say they're done, then look again.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "app": .object(["type": .string("string")]),
                    "task": .object(["type": .string("string"), "description": .string("What they should do, in one short sentence: Sign in to the bank.")]),
                ]),
                "required": .array([.string("app"), .string("task")]),
            ])
        ),
        ToolSpec(
            name: "press_keys",
            description: "Press a key or shortcut in an app, after the person approves: return, escape, tab, cmd+s, ctrl+shift+z.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "app": .object(["type": .string("string")]),
                    "keys": .object(["type": .string("string"), "description": .string("Key names and modifiers joined with +.")]),
                    "reason": .object(["type": .string("string")]),
                ]),
                "required": .array([.string("app"), .string("keys")]),
            ])
        ),
    ]

    func useComputer(_ call: ToolCall, as agent: Agent) async -> String {
        guard rest.computerUse else { return "Computer use is off. Ask \(userName) to switch it on in Settings ▸ Mac apps." }
        struct Arguments: Decodable { let app: String?; let reason: String?; let ref: String?; let text: String?; let keys: String?; let task: String? }
        let arguments = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8))

        if call.name == "list_open_apps" {
            let card = addCard(Activity(kind: .openApps, subject: "Looked at which apps are open"), to: agent.id)
            do {
                let apps = try await desktop.openApps()
                let output = apps.isEmpty ? "No apps are open." : apps.joined(separator: "\n")
                settle(card.id, of: agent.id, .done, output: output)
                return output
            } catch {
                return failComputer(card.id, agent.id, error)
            }
        }

        let app = arguments?.app?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !app.isEmpty else { return "\(call.name) needs the app's name." }
        if call.name == "hand_over" { return await handOver(app, task: arguments?.task, as: agent) }
        if call.name != "look_at_app" { return await operate(call.name, in: app, arguments: (arguments?.ref, arguments?.text, arguments?.keys, arguments?.reason), as: agent) }
        let allowed = lookAllowed[agent.id]?.contains(app.lowercased()) == true
        guard let card = await showCard(
            Activity(kind: .lookAt, subject: app, reason: arguments?.reason, app: app), to: agent.id, asking: !allowed
        ) else {
            return "\(userName) said no to looking at \(app). Do not ask again for it in this answer."
        }
        lookAllowed[agent.id, default: []].insert(app.lowercased())
        do {
            let window = try await desktop.look(at: app)
            looks[agent.id, default: [:]][app.lowercased()] = window
            settle(card.id, of: agent.id, .done, output: window.outline)
            return window.outline.isEmpty ? "\(app) shows nothing readable." : window.outline
        } catch {
            return failComputer(card.id, agent.id, error)
        }
    }

    /// One click, typed text or key press: checked against the latest look, shown as a card with
    /// Run or Deny, and the look is spent either way.
    func operate(
        _ name: String, in app: String, arguments: (ref: String?, text: String?, keys: String?, reason: String?), as agent: Agent
    ) async -> String {
        let key = app.lowercased()
        let action: DesktopAction
        let subject: String
        if name == "press_keys" {
            let keys = arguments.keys?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            guard DesktopAction.isKeys(keys) else { return "press_keys needs keys like return or cmd+s." }
            action = .press(app: app, keys: keys)
            subject = "Press \(keys)"
        } else {
            guard let window = looks[agent.id]?[key] else {
                return "Look at \(app) first with look_at_app: steps act on the latest look, and each step uses it up."
            }
            let ref = (arguments.ref ?? "").trimmingCharacters(in: CharacterSet(charactersIn: " []@"))
            guard let control = window.controls[ref] else {
                return "There is no \(ref.isEmpty ? "ref" : ref) in your latest look at \(app). Use a ref from it, like [e8]."
            }
            if name == "type_in_app" {
                let text = arguments.text ?? ""
                guard !text.isEmpty, text.count <= 2_000 else { return "type_in_app needs text, at most 2,000 characters." }
                action = .type(ref: window.qualified(ref), text: text)
                subject = "Type “\(text)” into \(control)"
            } else {
                action = .click(ref: window.qualified(ref))
                subject = "Click \(control)"
            }
        }
        // Whatever happens next, the window may change: the next step needs a fresh look.
        looks[agent.id]?[key] = nil

        guard let card = await showCard(
            Activity(kind: .operate, subject: subject, reason: arguments.reason, app: app), to: agent.id, asking: true
        ) else {
            return "\(userName) said no. Do not try the same step again; ask them what they want instead."
        }
        do {
            let result = try await desktop.act(action)
            settle(card.id, of: agent.id, .done, output: result)
            return result + " Look at \(app) again before the next step."
        } catch {
            return failComputer(card.id, agent.id, error)
        }
    }

    /// The person takes the app for a while. The teammate waits on the card and forgets what it saw.
    func handOver(_ app: String, task: String?, as agent: Agent) async -> String {
        let task = task?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !task.isEmpty else { return "hand_over needs the task, in one sentence." }
        looks[agent.id]?[app.lowercased()] = nil
        guard let card = await showCard(Activity(kind: .handOver, subject: task, app: app), to: agent.id, asking: true) else {
            return "\(userName) did not do it. Do not ask again; tell them what is left and stop there."
        }
        updateMessage(card.id, in: agent.id) { $0.activity?.status = .done }
        return "\(userName) says it's done. Look at \(app) again before you go on; never ask what they typed."
    }

    func failComputer(_ cardID: UUID, _ agentID: UUID, _ error: Error) -> String {
        settle(cardID, of: agentID, .failed, output: error.localizedDescription)
        return "Failed: \(error.localizedDescription)"
    }
}
