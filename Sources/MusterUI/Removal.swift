import AppKit
import MusterCore

/// Something about to be taken away for good: what it is, what goes with it, and the word on the
/// button. Every delete that cannot be undone goes through here, so none happens on one click.
/// `RemovalTests` keeps those calls out of the other views.
@MainActor
struct Removal {
    let title: String
    let message: String
    var button = "Delete"
    let perform: () -> Void

    /// Asks over the window or sheet in front, as macOS does. Return does not delete: the
    /// destructive button is only ever pressed on purpose.
    func ask() {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let confirm = alert.addButton(withTitle: button)
        confirm.hasDestructiveAction = true
        confirm.keyEquivalent = ""
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            alert.beginSheetModal(for: window) { answer in
                if answer == .alertFirstButtonReturn { perform() }
            }
        } else if alert.runModal() == .alertFirstButtonReturn {
            perform()
        }
    }

    static func teammate(_ agent: Agent, from model: AppModel, then: @escaping () -> Void = {}) -> Removal {
        Removal(
            title: "Delete \(agent.name)?",
            message: "Its conversation, memories and routines are deleted too. This can’t be undone."
        ) { model.deleteAgent(agent.id); then() }
    }

    static func room(_ room: Room, from model: AppModel, then: @escaping () -> Void = {}) -> Removal {
        Removal(
            title: "Delete \(room.name)?",
            message: "Its messages and what the room remembers are deleted. Its teammates stay. This can’t be undone."
        ) { model.deleteRoom(room.id); then() }
    }

    static func conversation(with agent: Agent, in model: AppModel) -> Removal {
        Removal(
            title: "Clear the conversation with \(agent.name)?",
            message: "Every message is deleted. \(agent.name) keeps its memories. This can’t be undone.",
            button: "Clear"
        ) { model.clearConversation(agent.id) }
    }

    static func conversation(in room: Room, of model: AppModel) -> Removal {
        Removal(
            title: "Clear the conversation in \(room.name)?",
            message: "Every message is deleted. The room keeps its memories. This can’t be undone.",
            button: "Clear"
        ) { model.clearRoom(room.id) }
    }

    static func connector(_ connector: Connector, from model: AppModel, then: @escaping () -> Void = {}) -> Removal {
        Removal(
            title: "Remove \(connector.name)?",
            message: "Teammates lose its tools, and its sign-in is deleted from your Keychain.",
            button: "Remove"
        ) { model.deleteConnector(connector.id); then() }
    }

    static func routine(_ routine: Routine, from model: AppModel) -> Removal {
        Removal(
            title: "Delete \(routine.title.isEmpty ? "this routine" : "“\(routine.title)”")?",
            message: "It stops running. To stop it for a while, switch it off instead."
        ) { model.deleteRoutine(routine.id) }
    }

    static func skill(_ skill: Skill, from model: AppModel, then: @escaping () -> Void = {}) -> Removal {
        Removal(
            title: "Remove \(skill.name)?",
            message: "Its folder is deleted from Muster, and the teammates that use it lose it.",
            button: "Remove"
        ) { try? model.removeSkill(skill.id); then() }
    }

    static func mailbox(_ account: MailAccount, from model: AppModel) -> Removal {
        Removal(
            title: "Remove \(account.address)?",
            message: "Its password is deleted from your Keychain. Your email is not touched.",
            button: "Remove"
        ) { model.deleteMailAccount(account.id) }
    }

    static func googleAccount(_ account: GoogleAccount, from model: AppModel) -> Removal {
        Removal(
            title: "Remove this Google account?",
            message: "It is signed out. Teammates that read it go back to the first account.",
            button: "Remove"
        ) { model.removeGoogleAccount(account.id) }
    }

    static func login(_ login: VaultLogin, from model: AppModel) -> Removal {
        Removal(
            title: "Delete the login for \(login.site)?",
            message: "Its password is deleted from your Keychain. This can’t be undone."
        ) { model.deleteLogin(login.id) }
    }

    static func card(_ card: VaultCard, from model: AppModel) -> Removal {
        Removal(title: "Delete this card?", message: "It is deleted from your Keychain. This can’t be undone.") {
            model.deleteCard(card.id)
        }
    }

    static func address(_ address: VaultAddress, from model: AppModel) -> Removal {
        Removal(title: "Delete \(address.label)?", message: "Teammates can no longer fill it in. This can’t be undone.") {
            model.deleteAddress(address.id)
        }
    }

    static func telegram(from model: AppModel) -> Removal {
        Removal(
            title: "Disconnect Telegram?",
            message: "The bot’s token is deleted. To connect again you paste it and pair your chat.",
            button: "Disconnect"
        ) { model.disconnectTelegram() }
    }

    static func slack(from model: AppModel) -> Removal {
        Removal(
            title: "Disconnect Slack?",
            message: "Both tokens are deleted. To connect again you paste them and pair your chat.",
            button: "Disconnect"
        ) { model.disconnectSlack() }
    }

    static func xAccount(from model: AppModel) -> Removal {
        Removal(
            title: "Disconnect X?",
            message: "Your X API keys and tokens are deleted from your Keychain. Teammates can still draft posts for you to copy.",
            button: "Disconnect"
        ) { model.disconnectX() }
    }

    /// A provider's or a service's key, from the Keychain.
    static func key(for service: String, perform: @escaping () -> Void) -> Removal {
        Removal(
            title: "Remove the \(service) key?",
            message: "It is deleted from your Keychain. What runs on it stops until you paste a key again.",
            button: "Remove", perform: perform
        )
    }
}
