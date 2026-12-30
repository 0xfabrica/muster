import Foundation
import MusterCore
import Testing

@Suite("Phase 2: Overlay geometry and double-Escape emergency stop")
struct DesktopGuidanceTests {
    @Test func overlayPlacementHandlesMixedDisplayScalesAndSecondDisplay() throws {
        // Primary Retina (2x) display: 0..1512 x 0..982
        // Secondary external (1x) display to the right: 1512..3432 x 0..1080
        let primary = DesktopDisplayMetrics(
            displayID: 1,
            frame: DesktopRect(x: 0, y: 0, width: 1512, height: 982),
            scale: 2.0
        )
        let secondary = DesktopDisplayMetrics(
            displayID: 2,
            frame: DesktopRect(x: 1512, y: 0, width: 1920, height: 1080),
            scale: 1.0
        )
        let displays = [primary, secondary]

        // Control on primary 2x Retina display snaps to 0.5 pt increments.
        let axPrimary = DesktopRect(x: 100.3, y: 80.2, width: 300.4, height: 32.1)
        let placedPrimary = try #require(DesktopOverlayGeometry.appKitRect(
            for: axPrimary, displays: displays, primaryDisplayHeight: 982
        ))
        #expect(placedPrimary.displayID == 1)
        #expect(placedPrimary.scale == 2.0)
        #expect(placedPrimary.x == 100.5)
        // AppKit Y = 982 - 80.2 - 32.1 = 869.7 -> snapped to 0.5 = 869.5
        #expect(placedPrimary.y == 869.5)

        // Control on secondary 1x display snaps to 1.0 pt increments.
        let axSecondary = DesktopRect(x: 1620.4, y: 120.6, width: 200.4, height: 40.3, displayID: 2)
        let placedSecondary = try #require(DesktopOverlayGeometry.appKitRect(
            for: axSecondary, displays: displays, primaryDisplayHeight: 982
        ))
        #expect(placedSecondary.displayID == 2)
        #expect(placedSecondary.scale == 1.0)
        #expect(placedSecondary.x == 1620.0)
        // AppKit Y = 982 - 120.6 - 40.3 = 821.1 -> snapped to 1.0 = 821.0
        #expect(placedSecondary.y == 821.0)

        // Off-screen control returns nil (overlay hidden).
        let offScreen = DesktopRect(x: 9000, y: 100, width: 100, height: 30)
        #expect(DesktopOverlayGeometry.appKitRect(for: offScreen, displays: displays, primaryDisplayHeight: 982) == nil)
    }

    @Test func overlayRecomputesOnMovedWindowAndHidesOnResizeOcclusionOrStaleRef() throws {
        let primary = DesktopDisplayMetrics(
            displayID: 1,
            frame: DesktopRect(x: 0, y: 0, width: 1440, height: 900),
            scale: 2.0
        )
        let gen1 = DesktopSnapshotGeneration(backend: .nativeAX, snapshotID: "n1", sequence: 1, capturedAt: .now)
        let gen2 = DesktopSnapshotGeneration(backend: .nativeAX, snapshotID: "n2", sequence: 2, capturedAt: .now)
        let winRect = DesktopRect(x: 100, y: 100, width: 600, height: 400)
        let ctrlRect = DesktopRect(x: 140, y: 160, width: 200, height: 32)
        let target = DesktopTarget(
            app: DesktopAppInstance(appName: "Notes", processID: 500),
            window: DesktopWindowID(windowID: "win-1", title: "Notes")
        )
        let overlay = DesktopOverlayTarget(
            agentID: UUID(),
            mode: .guide,
            target: target,
            generation: gen1,
            controlRef: "e1",
            controlLabel: "textfield “Title”",
            bounds: ctrlRect,
            windowBounds: winRect,
            caption: "Rename here"
        )

        // Pure translation recomputes bounds cleanly.
        let movedWindow = DesktopRect(x: 250, y: 150, width: 600, height: 400)
        let recomputed = try #require(DesktopOverlayGeometry.recomputeOnWindowChange(
            controlBounds: ctrlRect, previousWindow: winRect, currentWindow: movedWindow
        ))
        #expect(recomputed.x == 290)
        #expect(recomputed.y == 210)
        #expect(!DesktopOverlayGeometry.shouldHide(
            overlay: overlay, currentGeneration: gen1, currentWindowBounds: movedWindow,
            isOccluded: false, displays: [primary], primaryDisplayHeight: 900
        ))

        // Resize hides overlay until fresh observation.
        let resizedWindow = DesktopRect(x: 100, y: 100, width: 720, height: 400)
        #expect(DesktopOverlayGeometry.shouldHide(
            overlay: overlay, currentGeneration: gen1, currentWindowBounds: resizedWindow,
            isOccluded: false, displays: [primary], primaryDisplayHeight: 900
        ))

        // Occlusion hides overlay.
        #expect(DesktopOverlayGeometry.shouldHide(
            overlay: overlay, currentGeneration: gen1, currentWindowBounds: winRect,
            isOccluded: true, displays: [primary], primaryDisplayHeight: 900
        ))

        // Stale snapshot generation hides overlay.
        #expect(DesktopOverlayGeometry.shouldHide(
            overlay: overlay, currentGeneration: gen2, currentWindowBounds: winRect,
            isOccluded: false, displays: [primary], primaryDisplayHeight: 900
        ))
    }

    @Test func doubleEscapeTriggersWithinOneSecondAndIgnoresHeldRepeatKeys() {
        var detector = DoubleEscapeDetector(window: 1.0)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Held Escape key (isRepeat == true) NEVER triggers emergency stop.
        let first = detector.recordKeyDown(keyCode: DoubleEscapeDetector.escapeKeyCode, isRepeat: false, at: t0)
        #expect(!first)
        for step in 1...10 {
            let repeated = detector.recordKeyDown(
                keyCode: DoubleEscapeDetector.escapeKeyCode,
                isRepeat: true,
                at: t0.addingTimeInterval(Double(step) * 0.05)
            )
            #expect(!repeated)
        }

        // Second non-repeat press after 1.2 s (> 1.0 s window) resets and does NOT trigger.
        let tooLate = detector.recordKeyDown(keyCode: DoubleEscapeDetector.escapeKeyCode, isRepeat: false, at: t0.addingTimeInterval(1.2))
        #expect(!tooLate)

        // An intervening non-Escape key clears the pending first press.
        let otherKey = detector.recordKeyDown(keyCode: 49, isRepeat: false, at: t0.addingTimeInterval(1.4))
        #expect(!otherKey)
        let freshFirst = detector.recordKeyDown(keyCode: DoubleEscapeDetector.escapeKeyCode, isRepeat: false, at: t0.addingTimeInterval(1.5))
        #expect(!freshFirst)

        // Distinct second Escape within 1.0 s triggers!
        let triggered = detector.recordKeyDown(keyCode: DoubleEscapeDetector.escapeKeyCode, isRepeat: false, at: t0.addingTimeInterval(2.1))
        #expect(triggered)

        // Immediately after trigger, state is reset.
        let afterReset = detector.recordKeyDown(keyCode: DoubleEscapeDetector.escapeKeyCode, isRepeat: false, at: t0.addingTimeInterval(2.3))
        #expect(!afterReset)
    }

    @MainActor
    @Test func guideAndPreviewSetOverlayWithZeroWritesAndEmergencyStopPreservesUnrelatedChats() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = StateStore(fileURL: dir.appendingPathComponent("state.json"))

        let bridge = FakeAXSystemBridge()
        let notesApp = DesktopAppInstance(appName: "Notes", bundleID: "com.apple.Notes", processID: 1200)
        bridge.windowsByApp["notes"] = RawAXWindowSnapshot(
            app: notesApp,
            window: DesktopWindowID(windowID: "ax:1200:main", title: "Meeting Notes"),
            root: RawAXNode(
                role: "AXWindow",
                title: "Meeting Notes",
                children: [
                    RawAXNode(
                        role: "AXTextField",
                        title: "Title",
                        value: "April",
                        bounds: DesktopRect(x: 120, y: 90, width: 260, height: 28),
                        isValueSettable: true
                    ),
                ]
            )
        )
        let native = NativeAXObserver(bridge: bridge)
        let legacyDesktop = FakeDesktop()

        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [
                call("preview_action", #"{"app":"Notes","ref":"e1","proposed_value":"June","summary":"Rename title"}"#, id: "p1"),
                call("type_in_app", #"{"app":"Notes","ref":"e1","text":"June"}"#, id: "w1"),
            ],
            [.text("Here is how to rename the title to June.")],
        ])

        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: legacyDesktop,
            nativeDesktopObserver: native
        ).offeringEveryTool()

        model.setComputerUse(true)
        let agent = try #require(model.agents.first)
        model.setDesktopMode(.preview, for: agent.id)
        model.send("Show me how you'd rename it to June.", to: agent.id)

        await eventually { model.isWaitingForApproval(agent.id) }
        let look = try #require(model.pendingApproval(of: agent.id))
        model.resolveApproval(look.id, approve: true)
        await model.waitForReply(agent.id)

        // Preview set the verified overlay target, blocked type_in_app, and performed zero writes.
        #expect(legacyDesktop.actions.isEmpty)
        let overlay = try #require(model.activeDesktopOverlay)
        #expect(overlay.mode == .preview)
        #expect(overlay.controlRef == "e1")
        #expect(overlay.proposedValue == "June")

        // Emergency stop dismisses overlay, clears grants/modes, and leaves unrelated conversations intact.
        let other = model.addAgent()
        model.emergencyStopDesktopSessions(reason: "Emergency stop (Esc ×2)")
        #expect(model.activeDesktopOverlay == nil)
        #expect(!model.hasActiveDesktopSessions)
        #expect(model.desktopMode(for: agent.id) == nil)
        #expect(model.agent(other.id) != nil)
    }

    @MainActor
    @Test func emergencyStopWhileAwaitingApprovalDismissesCardAndBlocksLateApproval() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = StateStore(fileURL: dir.appendingPathComponent("state.json"))

        let fixture = DeterministicDesktopFixture()
        let desktop = FakeDesktop()
        desktop.installed = false
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("click_in_app", #"{"app":"Notes","ref":"e4"}"#)],
            [.text("Stopped.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: desktop,
            nativeDesktopObserver: fixture
        ).offeringEveryTool()

        model.setComputerUse(true)
        let agent = try #require(model.agents.first)
        model.setDesktopMode(.background, for: agent.id)
        model.send("Pin note", to: agent.id)

        await eventually { model.isWaitingForApproval(agent.id) }
        let look = try #require(model.pendingApproval(of: agent.id))
        model.resolveApproval(look.id, approve: true)

        await eventually { model.pendingApproval(of: agent.id)?.activity.kind == .operate }
        let click = try #require(model.pendingApproval(of: agent.id))

        // Emergency stop while waiting for approval.
        model.emergencyStopDesktopSessions(reason: "Emergency stop (Esc ×2)")
        // Late approval arrives after stop -> must never trigger click.
        model.resolveApproval(click.id, approve: true)
        await model.waitForReply(agent.id)

        #expect(fixture.dispatched.isEmpty)
        #expect(desktop.actions.isEmpty)
        #expect(!model.hasActiveDesktopSessions)
    }
}
