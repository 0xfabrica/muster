import Foundation
import MusterCore
import Testing

/// Answers from a list instead of the real tool, and counts what it was asked.
final class FakeDesktop: DesktopReader, @unchecked Sendable {
    var looked: [String] = []
    var actions: [DesktopAction] = []
    var installed = true

    func toolURL() -> URL? { installed ? URL(fileURLWithPath: "/usr/local/bin/agent-desktop") : nil }
    func isTrusted() -> Bool { true }
    func openApps() async throws -> [String] { ["Finder", "Safari"] }
    func look(at app: String) async throws -> DesktopWindow {
        guard installed else { throw DesktopError.notInstalled }
        looked.append(app)
        return DesktopWindow(
            app: app, snapshotID: "s\(looked.count)",
            outline: "window “\(app)”\n  button “Reload” [e2]\n  textfield “Address” [e3]",
            controls: ["e2": "button “Reload”", "e3": "textfield “Address”"]
        )
    }

    func act(_ action: DesktopAction) async throws -> String {
        actions.append(action)
        return "Done."
    }
}

@Suite("Computer use output")
struct DesktopOutputTests {
    @Test func anOutlineKeepsWhatHasAName() throws {
        let json = """
        {"version":"2.6","ok":true,"command":"snapshot","data":{"app":"Finder","snapshot_id":"s1","tree":
        {"role":"window","name":"Downloads","children":[
          {"role":"group","children":[{"role":"button","name":"Back","ref_id":"@s1:e4"},{"role":"textfield","name":"Search","value":"invoice","ref_id":"@s1:e5"}]},
          {"role":"row","name":"report.pdf"}]}}}
        """
        let window = try DesktopOutput.window("Finder", from: Data(json.utf8))
        #expect(window.outline == """
        window “Downloads”
          button “Back” [e4]
          textfield “Search” = invoice [e5]
          row “report.pdf”
        """)
        #expect(window.snapshotID == "s1")
        #expect(window.controls["e5"] == "textfield “Search”")
        #expect(window.qualified("e4") == "@s1:e4")
    }

    @Test func anErrorSaysWhatToDo() {
        let json = #"{"ok":false,"error":{"code":"APP_NOT_FOUND","message":"No app called Safar.","suggestion":"Run list-apps."}}"#
        #expect(throws: DesktopError.failed("No app called Safar. Run list-apps.")) {
            try DesktopOutput.window("Safari", from: Data(json.utf8))
        }
    }

    @Test func keysAndResultsReadPlainly() throws {
        #expect(DesktopAction.isKeys("cmd+s"))
        #expect(DesktopAction.isKeys("return"))
        #expect(!DesktopAction.isKeys("cmd+"))
        #expect(!DesktopAction.isKeys("rm -rf"))
        #expect(DesktopAction.press(app: "TextEdit", keys: "cmd+s") != .click(ref: "@s1:e1"))
        let unconfirmed = #"{"ok":true,"command":"click","disposition":{"delivery":"delivered_unverified","retry":"unsafe"}}"#
        #expect(try DesktopOutput.result(from: Data(unconfirmed.utf8)).contains("did not confirm"))
    }

    @Test func appsComeAsAListOrInsideOne() throws {
        let plain = #"{"ok":true,"data":[{"name":"Safari"},{"name":"Finder"}]}"#
        let wrapped = #"{"ok":true,"data":{"apps":[{"name":"Notes"}]}}"#
        #expect(try DesktopOutput.apps(from: Data(plain.utf8)) == ["Finder", "Safari"])
        #expect(try DesktopOutput.apps(from: Data(wrapped.utf8)) == ["Notes"])
    }
}

@MainActor
@Suite("Computer use in the harness", .serialized)
struct ComputerUseTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    func harness(_ provider: ScriptedProvider, desktop: FakeDesktop) -> AppModel {
        AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider }, desktop: desktop).offeringEveryTool()
    }

    @Test func theToolsAppearOnlyOnceSwitchedOn() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([[.text("Hi.")], [.text("Hi again.")]])
        let model = harness(provider, desktop: FakeDesktop())
        let agent = try #require(model.agents.first)
        model.send("hi", to: agent.id)
        await model.waitForReply(agent.id)
        #expect(provider.received.last?.tools.contains { $0.name == "look_at_app" } == false)

        model.setComputerUse(true)
        model.send("hi", to: agent.id)
        await model.waitForReply(agent.id)
        #expect(provider.received.last?.tools.contains { $0.name == "look_at_app" } == true)
    }

    @Test func listingIsFreeAndLookingWaitsForAYesOncePerApp() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let desktop = FakeDesktop()
        let provider = ScriptedProvider([
            [call("list_open_apps", "{}")],
            [call("look_at_app", #"{"app":"Safari","reason":"to read the open page"}"#)],
            [call("look_at_app", #"{"app":"safari"}"#, id: "call_2")],
            [.text("The page has a Reload button.")],
        ])
        let model = harness(provider, desktop: desktop)
        model.setComputerUse(true)
        let agent = try #require(model.agents.first)

        model.send("what's on my screen?", to: agent.id)
        await eventually { model.isWaitingForApproval(agent.id) }
        #expect(desktop.looked.isEmpty)
        let listed = try #require(model.messages(for: agent.id).first { $0.activity?.kind == .openApps })
        #expect(listed.activity?.status == .done)
        let card = try #require(model.messages(for: agent.id).last { $0.activity?.kind == .lookAt })
        #expect(card.activity?.status == .waiting)
        #expect(card.activity?.reason == "to read the open page")

        model.resolveApproval(card.id, approve: true)
        await model.waitForReply(agent.id)
        // The second look at the same app in the same answer went through without asking.
        #expect(desktop.looked == ["Safari", "safari"])
        let looks = model.messages(for: agent.id).compactMap(\.activity).filter { $0.kind == .lookAt }
        #expect(looks.map(\.status) == [.done, .done])
        #expect(provider.received[2].turns.last?.content?.contains("button “Reload”") == true)
    }

    @Test func aNoIsKeptAndAMissingToolSaysHowToInstall() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let desktop = FakeDesktop()
        desktop.installed = false
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Mail"}"#)],
            [.text("Fine.")],
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [.text("Install it.")],
        ])
        let model = harness(provider, desktop: desktop)
        model.setComputerUse(true)
        let agent = try #require(model.agents.first)

        model.send("check mail", to: agent.id)
        await eventually { model.isWaitingForApproval(agent.id) }
        let card = try #require(model.messages(for: agent.id).last { $0.activity != nil })
        model.resolveApproval(card.id, approve: false)
        await model.waitForReply(agent.id)
        #expect(provider.received[1].turns.last?.content?.contains("said no") == true)

        model.send("notes then", to: agent.id)
        await eventually { model.isWaitingForApproval(agent.id) }
        let second = try #require(model.messages(for: agent.id).last { $0.activity != nil })
        model.resolveApproval(second.id, approve: true)
        await model.waitForReply(agent.id)
        #expect(model.messages(for: agent.id).first { $0.id == second.id }?.activity?.status == .failed)
        #expect(provider.received[3].turns.last?.content?.contains("Settings ▸ Mac apps ▸ Other apps") == true)
    }
}


@MainActor
@Suite("Acting in other apps", .serialized)
struct ComputerActingTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test func aClickNamesItsControlWaitsForRunAndSpendsTheLook() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let desktop = FakeDesktop()
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Safari"}"#)],
            [call("click_in_app", #"{"app":"Safari","ref":"e2","reason":"reload the page"}"#)],
            [call("type_in_app", #"{"app":"Safari","ref":"e3","text":"muster.app"}"#)],
            [.text("Reloaded.")],
        ])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider }, desktop: desktop).offeringEveryTool()
        model.setComputerUse(true)
        let agent = try #require(model.agents.first)

        model.send("reload safari", to: agent.id)
        await eventually { model.isWaitingForApproval(agent.id) }
        let look = try #require(model.messages(for: agent.id).last { $0.activity != nil })
        model.resolveApproval(look.id, approve: true)

        await eventually { model.messages(for: agent.id).contains { $0.activity?.kind == .operate } }
        let click = try #require(model.messages(for: agent.id).last { $0.activity?.kind == .operate })
        #expect(click.activity?.subject == "Click button “Reload”")
        #expect(click.activity?.status == .waiting)
        #expect(desktop.actions.isEmpty)
        model.resolveApproval(click.id, approve: true)
        await model.waitForReply(agent.id)

        #expect(desktop.actions == [.click(ref: "@s1:e2")])
        // The typing came after the click without a new look, so it was refused before any card.
        #expect(model.messages(for: agent.id).filter { $0.activity?.kind == .operate }.count == 1)
        #expect(provider.received[3].turns.last?.content?.contains("Look at Safari first") == true)
    }

    @Test func anUnknownRefOrADenialDoesNothing() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let desktop = FakeDesktop()
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("click_in_app", #"{"app":"Notes","ref":"e99"}"#)],
            [call("press_keys", #"{"app":"Notes","keys":"cmd+n"}"#)],
            [.text("Okay.")],
        ])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider }, desktop: desktop).offeringEveryTool()
        model.setComputerUse(true)
        let agent = try #require(model.agents.first)

        model.send("new note", to: agent.id)
        await eventually { model.isWaitingForApproval(agent.id) }
        let look = try #require(model.messages(for: agent.id).last { $0.activity != nil })
        model.resolveApproval(look.id, approve: true)
        await eventually { model.messages(for: agent.id).contains { $0.activity?.kind == .operate } }
        #expect(provider.received[2].turns.last?.content?.contains("There is no e99") == true)

        let press = try #require(model.messages(for: agent.id).last { $0.activity?.kind == .operate })
        #expect(press.activity?.subject == "Press cmd+n")
        model.resolveApproval(press.id, approve: false)
        await model.waitForReply(agent.id)
        #expect(desktop.actions.isEmpty)
        #expect(model.messages(for: agent.id).first { $0.id == press.id }?.activity?.status == .denied)
    }

    @Test func aHandOverWaitsForThePersonAndForgetsTheLook() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let desktop = FakeDesktop()
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Safari"}"#)],
            [call("hand_over", #"{"app":"Safari","task":"Sign in to the bank."}"#)],
            [call("click_in_app", #"{"app":"Safari","ref":"e2"}"#)],
            [.text("Signed in, carrying on.")],
        ])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider }, desktop: desktop).offeringEveryTool()
        model.setComputerUse(true)
        let agent = try #require(model.agents.first)

        model.send("check my balance", to: agent.id)
        await eventually { model.isWaitingForApproval(agent.id) }
        let look = try #require(model.messages(for: agent.id).last { $0.activity != nil })
        model.resolveApproval(look.id, approve: true)
        await eventually { model.messages(for: agent.id).contains { $0.activity?.kind == .handOver } }
        let turn = try #require(model.messages(for: agent.id).last { $0.activity?.kind == .handOver })
        #expect(turn.activity?.subject == "Sign in to the bank.")
        #expect(turn.activity?.status == .waiting)

        model.resolveApproval(turn.id, approve: true)
        await model.waitForReply(agent.id)
        #expect(model.messages(for: agent.id).first { $0.id == turn.id }?.activity?.status == .done)
        #expect(provider.received[2].turns.last?.content?.contains("says it's done") == true)
        // The look from before the person's turn no longer counts.
        #expect(provider.received[3].turns.last?.content?.contains("Look at Safari first") == true)
        #expect(desktop.actions.isEmpty)
    }
}
