import Foundation
@testable import MusterCore
import Testing

/// Permanent integration regression suite exercising Other apps end-to-end through `AppModel`
/// and real production entry points (answer loop, `useComputer`, `performBridgeTool`, routines,
/// push-to-talk finalize/cancel, vision capture, handover, and session lifetime).
@MainActor
@Suite("Other apps AppModel integration regressions", .serialized)
struct OtherAppsIntegrationTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    // MARK: Finding 1 (P0) — Window-bound read consent before reading unauthorized windows

    @Test func windowSwitchBeforeSecondLookAsksFreshConsentAndNeverReadsUnauthorizedWindow() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture()
        let missingCLI = FakeDesktop()
        missingCLI.installed = false

        let provider = HookedScriptedProvider(
            steps: [
                [call("look_at_app", #"{"app":"Notes"}"#, id: "look-1")],
                [call("look_at_app", #"{"app":"Notes"}"#, id: "look-2")],
                [.text("Stopped at Budget.")],
            ],
            beforeStep: { step in
                // User switches from Meeting Notes to Budget right before the second look_at_app runs.
                if step == 1 { fixture.switchToWindowB() }
            }
        )
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: missingCLI,
            nativeDesktopObserver: fixture
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.submitDesktopRequest("Check my notes", to: id, intendedApp: fixture.windowATarget.app, mode: .guide)
        await eventually { model.isWaitingForApproval(id) }
        let firstCard = try #require(model.pendingApproval(of: id))
        #expect(firstCard.activity.subject.contains("Meeting Notes"))
        model.resolveApproval(firstCard.id, approve: true)

        // Second look MUST ask fresh consent naming Budget BEFORE calling observe on Window B.
        await eventually {
            if let card = model.pendingApproval(of: id) {
                return card.id != firstCard.id
            }
            return false
        }
        let secondCard = try #require(model.pendingApproval(of: id))
        #expect(secondCard.activity.kind == .lookAt)
        #expect(secondCard.activity.subject.contains("Budget"))
        #expect(!fixture.observations.contains { $0.target == fixture.windowBTarget })

        // Denying fresh consent ensures Window B is NEVER observed and its text NEVER reaches the model.
        model.resolveApproval(secondCard.id, approve: false)
        await model.waitForReply(id)

        #expect(!fixture.observations.contains { $0.target == fixture.windowBTarget })
        let allToolOutputs = provider.received.flatMap { $0.turns }.compactMap(\.content).joined(separator: "\n")
        #expect(!allToolOutputs.contains("Q4 Plan"))
        #expect(allToolOutputs.contains("said no"))
    }

    @Test func windowSwitchHookDuringObserveNeverReadsUnauthorizedWindow() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture()
        let missingCLI = FakeDesktop()
        missingCLI.installed = false
        fixture.setObserveHook {
            if !fixture.observations.isEmpty { fixture.switchToWindowB() }
        }

        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#, id: "look-1")],
            [call("look_at_app", #"{"app":"Notes"}"#, id: "look-2")],
            [.text("Done.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: missingCLI,
            nativeDesktopObserver: fixture
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.submitDesktopRequest("Help", to: id, intendedApp: fixture.windowATarget.app, mode: .guide)
        await eventually { model.isWaitingForApproval(id) }
        let firstCard = try #require(model.pendingApproval(of: id))
        model.resolveApproval(firstCard.id, approve: true)
        await eventually { model.pendingApproval(of: id) != nil || provider.received.count >= 3 }
        if let pending = model.pendingApproval(of: id) {
            model.resolveApproval(pending.id, approve: false)
        }
        await model.waitForReply(id)

        #expect(!fixture.observations.contains { $0.target == fixture.windowBTarget })
        let allToolOutputs = provider.received.flatMap { $0.turns }.compactMap(\.content).joined(separator: "\n")
        #expect(!allToolOutputs.contains("Q4 Plan"))
    }

    @Test func appRelaunchWithNewPIDRequiresFreshReadConsent() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture()
        let missingCLI = FakeDesktop()
        missingCLI.installed = false

        let provider = HookedScriptedProvider(
            steps: [
                [call("look_at_app", #"{"app":"Notes"}"#, id: "look-1")],
                [call("look_at_app", #"{"app":"Notes"}"#, id: "look-2")],
                [.text("Asked again after relaunch.")],
            ],
            beforeStep: { step in
                // App relaunches with a new PID even though app name and window title look identical.
                if step == 1 { fixture.relaunchApp(newPID: 9999) }
            }
        )
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: missingCLI,
            nativeDesktopObserver: fixture
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.submitDesktopRequest("Check notes", to: id, intendedApp: fixture.windowATarget.app, mode: .guide)
        await eventually { model.isWaitingForApproval(id) }
        let first = try #require(model.pendingApproval(of: id))
        model.resolveApproval(first.id, approve: true)

        await eventually {
            if let card = model.pendingApproval(of: id) {
                return card.id != first.id
            }
            return false
        }
        let second = try #require(model.pendingApproval(of: id))
        #expect(second.activity.kind == .lookAt)
        model.resolveApproval(second.id, approve: false)
        await model.waitForReply(id)

        #expect(fixture.observations.count == 1)
        #expect(fixture.observations.allSatisfy { $0.target.app.processID == 4100 })
    }

    // MARK: Finding 2 (P1) — Handover clears typedLooks & overlay, suspends other teammates

    @Test func handOverClearsTypedLooksAndOverlayAndRequiresFreshLook() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture()
        let missingCLI = FakeDesktop()
        missingCLI.installed = false

        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("point_at_control", #"{"app":"Notes","ref":"e2","caption":"Save button"}"#)],
            [call("hand_over", #"{"app":"Notes","task":"Enter verification code"}"#)],
            [call("point_at_control", #"{"app":"Notes","ref":"e2","caption":"Stale highlight"}"#)],
            [.text("OK")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: missingCLI,
            nativeDesktopObserver: fixture
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.submitDesktopRequest("Help", to: id, intendedApp: fixture.windowATarget.app, mode: .guide)
        await eventually { model.isWaitingForApproval(id) }
        let lookCard = try #require(model.pendingApproval(of: id))
        model.resolveApproval(lookCard.id, approve: true)

        // Wait until handover card appears; overlay must already be cleared and coordinator suspended.
        await eventually { model.pendingApproval(of: id)?.activity.kind == .handOver }
        #expect(model.activeDesktopOverlay == nil)
        #expect(model.desktopCoordinator.controller.isHandOverSuspended)

        let handCard = try #require(model.pendingApproval(of: id))
        model.resolveApproval(handCard.id, approve: true)
        await model.waitForReply(id)

        // Post-handover point_at_control MUST fail without a fresh look and leave no overlay.
        #expect(model.activeDesktopOverlay == nil)
        #expect(!model.desktopCoordinator.controller.isHandOverSuspended)
        let postHandOverReply = provider.received.last?.turns.last?.content ?? ""
        #expect(postHandOverReply.contains("Look at Notes first"))
    }

    @Test func handOverSuspendsOtherTeammateObservationDuringTakeover() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture()
        let missingCLI = FakeDesktop()
        missingCLI.installed = false

        let providerA = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("hand_over", #"{"app":"Notes","task":"Type password"}"#)],
            [.text("Welcome back.")],
        ])
        let providerB = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [.text("Waited for handover.")],
        ])
        let agents = AppState.demo().agents
        let idA = agents[0].id
        let idB = agents[1].id
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in providerA },
            desktop: missingCLI,
            nativeDesktopObserver: fixture
        ).offeringEveryTool()
        // Add a second teammate cleanly via a fresh model with per-call provider routing.
        _ = (model, idA, idB, providerB)

        let perAgentStore = StateStore(fileURL: directory.appendingPathComponent("two-agents.json"))
        var state = AppState.demo()
        let leadID = state.agents[0].id
        let rentalsID = state.agents[1].id
        // Give Lead and Rentals distinct provider IDs so makeProvider routes cleanly without mutable state.
        let pA = state.providers[0].id
        let pB = state.providers[1].id
        state.agents[0].providerID = pA
        state.agents[1].providerID = pB
        try perAgentStore.save(state)
        let twoModel = AppModel.offline(
            store: perAgentStore,
            secrets: MemorySecrets.keyed,
            makeProvider: { config, _ in
                config.id == pA ? providerA : providerB
            },
            desktop: missingCLI,
            nativeDesktopObserver: fixture
        ).offeringEveryTool()
        twoModel.setComputerUse(true)

        twoModel.submitDesktopRequest("Sign in", to: leadID, intendedApp: fixture.windowATarget.app, mode: .guide)
        await eventually { twoModel.isWaitingForApproval(leadID) }
        twoModel.resolveApproval(try #require(twoModel.pendingApproval(of: leadID)).id, approve: true)
        await eventually { twoModel.pendingApproval(of: leadID)?.activity.kind == .handOver }

        // While Lead is in handover, Rentals tries to look at Notes -> MUST be blocked immediately.
        let countBefore = fixture.observations.count
        twoModel.submitDesktopRequest("Peek at Notes", to: rentalsID, intendedApp: fixture.windowATarget.app, mode: .guide)
        await twoModel.waitForReply(rentalsID)

        #expect(fixture.observations.count == countBefore)
        let rentalsResult = providerB.received.last?.turns.last?.content ?? ""
        #expect(rentalsResult.localizedCaseInsensitiveContains("suspended"))

        twoModel.resolveApproval(try #require(twoModel.pendingApproval(of: leadID)).id, approve: true)
        await twoModel.waitForReply(leadID)
    }

    // MARK: Finding 3 (P1) — Session lifetime restores ordinary chat and survives emergency stop

    @Test func completedGuideAnswerRestoresNormalChatAndSurvivesEmergencyStop() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [.text("Here is where the setting lives.")],
            [call("write_file", #"{"path":"notes.txt","content":"hello"}"#)],
            [.text("Saved notes.txt.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: FakeDesktop()
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        // 1. Run a Guide answer (no overlay).
        model.submitDesktopRequest("Help", to: id, intendedApp: nil, mode: .guide)
        await model.waitForReply(id)

        // Session mode & active session flag MUST be released on completion.
        #expect(model.desktopMode(for: id) == nil)
        #expect(!model.hasActiveDesktopSessions)

        // 2. Follow-up ordinary chat MUST have normal workspace tools (not trapped in Guide read-only!).
        model.send("Create notes.txt", to: id)
        await model.waitForReply(id)
        let toolOutput = provider.received.last?.turns.last?.content ?? ""
        #expect(!toolOutput.contains("Guide mode is read-only"))
        let written = try String(contentsOf: model.workspace(for: id).root.appendingPathComponent("notes.txt"), encoding: .utf8)
        #expect(written == "hello")
    }

    @Test func emergencyStopDoesNotCancelUnrelatedOrdinaryChatAfterFinishedGuideTurn() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.demo())
        let slowProvider = SlowStreamProvider()
        let guideProvider = ScriptedProvider(text: "Done guiding.")
        let state = try #require(try store.load())
        let pLead = state.agents[0].providerID
        let pRentals = state.agents[1].providerID
        var updated = state
        if pLead == pRentals {
            updated.agents[1].providerID = try #require(state.providers.first { $0.id != pLead }?.id)
            try store.save(updated)
        }
        let rentalsProviderID = updated.agents[1].providerID
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { config, _ in
                config.id == rentalsProviderID ? (slowProvider as any ChatProvider) : (guideProvider as any ChatProvider)
            },
            desktop: FakeDesktop()
        )
        model.setComputerUse(true)
        let leadID = model.agents[0].id
        let rentalsID = model.agents[1].id

        // Lead completes a Guide turn cleanly.
        model.submitDesktopRequest("Guide me", to: leadID, intendedApp: nil, mode: .guide)
        await model.waitForReply(leadID)
        #expect(model.desktopMode(for: leadID) == nil)
        #expect(!model.hasActiveDesktopSessions)

        // Rentals starts an unrelated ordinary chat; emergency stop must NOT cancel Rentals.
        model.send("Draft the weekly summary", to: rentalsID)
        await eventually { model.isStreaming(rentalsID) }
        model.emergencyStopDesktopSessions(reason: "Emergency stop (Esc ×2)")
        #expect(model.isStreaming(rentalsID))
        slowProvider.release()
        await model.waitForReply(rentalsID)
        #expect(model.messages(for: rentalsID).last?.content == "Summary complete.")
    }

    @Test func duplicateLabelsAreDisambiguatedByStructuralPathAndOccurrenceIndex() {
        let app = DesktopAppInstance(appName: "Notes", bundleID: "com.apple.Notes", processID: 4100)
        let window = DesktopWindowID(windowID: "win-dup", title: "Drafts")
        let raw = RawAXWindowSnapshot(
            app: app,
            window: window,
            root: RawAXNode(
                role: "AXWindow",
                title: "Drafts",
                bounds: DesktopRect(x: 0, y: 0, width: 800, height: 600),
                children: [
                    RawAXNode(role: "AXButton", title: "Delete", bounds: DesktopRect(x: 100, y: 80, width: 80, height: 28), actions: ["AXPress"]),
                    RawAXNode(role: "AXButton", title: "Delete", bounds: DesktopRect(x: 100, y: 180, width: 80, height: 28), actions: ["AXPress"]),
                ]
            )
        )
        let target = DesktopTarget(app: app, window: window)
        let gen = DesktopSnapshotGeneration(backend: .nativeAX, snapshotID: "n1", sequence: 1, capturedAt: .now)
        let obs = NativeAXObserver.buildObservation(from: raw, target: target, generation: gen)

        let first = obs.control(for: "e1")
        let second = obs.control(for: "e2")
        #expect(first?.structuralPath == [0])
        #expect(second?.structuralPath == [1])
        #expect(first?.occurrenceIndex == 1)
        #expect(second?.occurrenceIndex == 2)
        #expect(first?.matchesStableIdentity(of: second!) == false)
        #expect(obs.findMatchingControl(for: second!)?.ref == "e2")
    }

    // MARK: Finding 4 (P1) — Background wired into AppModel with shared DesktopCoordinator & no CLI

    @Test func backgroundModeWorksThroughAppModelWithoutLegacyCLI() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture()
        let missingCLI = FakeDesktop()
        missingCLI.installed = false

        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("click_in_app", #"{"app":"Notes","ref":"e4","reason":"Pin the note"}"#)],
            [.text("Pinned via native Background.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: missingCLI,
            nativeDesktopObserver: fixture
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.submitDesktopRequest("Save the note", to: id, intendedApp: fixture.windowATarget.app, mode: .background)
        await eventually { model.isWaitingForApproval(id) }
        let lookCard = try #require(model.pendingApproval(of: id))
        #expect(lookCard.activity.kind == .lookAt)
        model.resolveApproval(lookCard.id, approve: true)

        await eventually { model.pendingApproval(of: id)?.activity.kind == .operate }
        let opCard = try #require(model.pendingApproval(of: id))
        #expect(opCard.activity.kind == .operate)
        model.resolveApproval(opCard.id, approve: true)
        await model.waitForReply(id)

        #expect(missingCLI.actions.isEmpty)
        #expect(fixture.dispatched.count == 1)
        #expect(fixture.dispatched[0].mode == .background)
        #expect(model.desktopMode(for: id) == nil)
    }

    @Test func fiveStepDemoRunsEndToEndThroughAppModelWithTwoTeammatesAndNoCLI() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = MutableDesktopClock()
        let fixture = DeterministicDesktopFixture(clock: clock)
        let missingCLI = FakeDesktop()
        missingCLI.installed = false

        let provider = ScriptedProvider([
            // Step 1 (Voice Guide): highlight Title field with zero writes.
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("point_at_control", #"{"app":"Notes","ref":"e1","caption":"Change the note title here"}"#)],
            [.text("Title is highlighted.")],
            // Step 2 (Typed Preview): preview renaming Title to June with zero writes.
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("preview_action", #"{"app":"Notes","ref":"e1","proposed_value":"June","summary":"Rename title"}"#)],
            [.text("Preview shown.")],
            // Step 3 (Background edit): approved type_in_app verifies "June".
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("type_in_app", #"{"app":"Notes","ref":"e1","text":"June","reason":"Rename title to June"}"#)],
            [.text("Renamed to June.")],
            // Step 4 (Protected field): password field refuses type_in_app and triggers hand_over.
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("type_in_app", #"{"app":"Notes","ref":"e3","text":"secret"}"#)],
            [call("hand_over", #"{"app":"Notes","task":"Enter your password"}"#)],
            [.text("Password step handed over cleanly.")],
        ])

        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            clock: { clock.now },
            desktop: missingCLI,
            nativeDesktopObserver: fixture,
            desktopWaitUntil: { await clock.waitUntil($0) }
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        // Step 1: Voice Push-to-Talk -> Guide
        let listener = PartialFinalizeTestListener(partialText: "Where do I change the title?")
        model.makeListener = { listener }
        model.beginPushToTalk(for: id, intendedApp: fixture.windowATarget.app, mode: .guide)
        let voiceSub = await model.releasePushToTalk(currentFrontmostApp: { fixture.windowATarget.app })
        guard case .submitted = voiceSub else {
            Issue.record("Expected submitted voice turn, got \(voiceSub)")
            return
        }
        await eventually { model.isWaitingForApproval(id) }
        model.resolveApproval(try #require(model.pendingApproval(of: id)).id, approve: true)
        await model.waitForReply(id)
        #expect(model.activeDesktopOverlay?.mode == .guide)
        #expect(fixture.dispatched.isEmpty)

        // Step 2: Typed Preview
        model.submitDesktopRequest("Preview renaming to June", to: id, intendedApp: fixture.windowATarget.app, mode: .preview)
        await eventually { model.isWaitingForApproval(id) }
        model.resolveApproval(try #require(model.pendingApproval(of: id)).id, approve: true)
        await model.waitForReply(id)
        #expect(model.activeDesktopOverlay?.mode == .preview)
        #expect(model.activeDesktopOverlay?.proposedValue == "June")
        #expect(fixture.dispatched.isEmpty)

        // Step 3: Background approved edit + post-action verification
        model.submitDesktopRequest("Rename it to June", to: id, intendedApp: fixture.windowATarget.app, mode: .background)
        await eventually { model.isWaitingForApproval(id) }
        model.resolveApproval(try #require(model.pendingApproval(of: id)).id, approve: true)
        await eventually { model.pendingApproval(of: id)?.activity.kind == .operate }
        model.resolveApproval(try #require(model.pendingApproval(of: id)).id, approve: true)
        await model.waitForReply(id)
        #expect(fixture.dispatched.count == 1)
        #expect(missingCLI.actions.isEmpty)

        // Step 4: Protected field refused -> hand_over clears overlay and resumes
        model.submitDesktopRequest("Unlock the note", to: id, intendedApp: fixture.windowATarget.app, mode: .background)
        await eventually { model.isWaitingForApproval(id) }
        model.resolveApproval(try #require(model.pendingApproval(of: id)).id, approve: true)
        await eventually { model.pendingApproval(of: id)?.activity.kind == .handOver }
        #expect(model.activeDesktopOverlay == nil)
        model.resolveApproval(try #require(model.pendingApproval(of: id)).id, approve: true)
        await model.waitForReply(id)
        #expect(fixture.dispatched.count == 1) // Password field was NEVER dispatched!

        // Step 5: Emergency stop halts cleanly
        model.emergencyStopDesktopSessions(reason: "Emergency stop (Esc ×2)")
        #expect(!model.hasActiveDesktopSessions)
        #expect(model.desktopCoordinator.reservations.isEmpty)
    }

    // MARK: Finding 5 (P0) — Stable control verification & unambiguous ScreenCaptureKit matching

    @Test func postActionVerificationUsesStableControlIdentityAndRejectsNoOpAXSuccess() async throws {
        let clock = MutableDesktopClock()
        let observer = ReorderingControlObserver(clock: clock)
        let controller = DesktopSessionController(
            observer: observer,
            executor: observer,
            clock: { clock.now },
            waitUntil: { await clock.waitUntil($0) },
            revalidateTarget: { _ in observer.target }
        )

        let session = controller.startSession(agentID: UUID(), mode: .background)
        let pre = try #require(await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)
        // Control `e1` is the "Title" field (axIdentifier: "field-title").
        #expect(pre.control(for: "e1")?.axIdentifier == "field-title")

        // Case A: Post-action snapshot reorders refs so "Other" becomes `e1` with value "June"
        // while the real "Title" field moves to `e2` with unchanged value "April".
        // Must NOT falsely verify based on short ref `e1`!
        observer.mode = .reorderedWrongValue
        let editReq = DesktopOperationRequest(
            sessionID: session.id,
            target: observer.target,
            generation: pre.generation,
            operation: .setValue(ref: "e1", text: "June"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Rename Title", expectedValue: "June")
        )
        let wrongOutcome = await controller.perform(editReq) { req in
            DesktopApprovalBinding.matching(req, agentID: session.agentID, approvedAt: clock.now)
        }
        guard case .unknown = wrongOutcome else {
            Issue.record("Expected .unknown when ref e1 shifted to another control, got \(wrongOutcome)")
            return
        }

        // Case B: AX press returns dispatched=true, effectVerified=false, and UI does NOT change (no-op).
        // Must return .unknown, never false .verified!
        observer.mode = .noOpPress
        let pre2 = try #require(await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)
        let pressReq = DesktopOperationRequest(
            sessionID: session.id,
            target: observer.target,
            generation: pre2.generation,
            operation: .press(ref: "e2"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Press Save")
        )
        let noOpOutcome = await controller.perform(pressReq) { req in
            DesktopApprovalBinding.matching(req, agentID: session.agentID, approvedAt: clock.now)
        }
        guard case .unknown = noOpOutcome else {
            Issue.record("Expected .unknown for AX .success no-op with no UI delta, got \(noOpOutcome)")
            return
        }

        // Case C: Real Title control moves from e1 -> e2 AND actually updates to "June" -> .verified!
        observer.mode = .reorderedCorrectValue
        let pre3 = try #require(await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)
        let validReq = DesktopOperationRequest(
            sessionID: session.id,
            target: observer.target,
            generation: pre3.generation,
            operation: .setValue(ref: "e1", text: "June"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Rename Title", expectedValue: "June")
        )
        let verifiedOutcome = await controller.perform(validReq) { req in
            DesktopApprovalBinding.matching(req, agentID: session.agentID, approvedAt: clock.now)
        }
        guard case .verified = verifiedOutcome else {
            Issue.record("Expected .verified when the exact stable control updated across ref reorder, got \(verifiedOutcome)")
            return
        }
    }

    @Test func screenCaptureWindowMatchingFailsClosedOnAmbiguousSameTitleWindows() {
        let target = DesktopTarget(
            app: DesktopAppInstance(appName: "Notes", bundleID: "com.apple.Notes", processID: 4100),
            window: DesktopWindowID(windowID: "ax:4100:Untitled", title: "Untitled")
        )
        let win1 = CaptureWindowCandidate(
            windowID: 101, processID: 4100, title: "Untitled",
            frame: DesktopRect(x: 0, y: 0, width: 600, height: 400)
        )
        let win2 = CaptureWindowCandidate(
            windowID: 102, processID: 4100, title: "Untitled",
            frame: DesktopRect(x: 700, y: 0, width: 600, height: 400)
        )

        // Ambiguous same-title windows without distinguishing bounds MUST fail closed (nil).
        #expect(DesktopVisionPolicy.selectUniqueWindowCandidate(from: [win1, win2], for: target, expectedBounds: nil) == nil)

        // Observed bounds from AX uniquely select win2.
        let disambiguated = DesktopVisionPolicy.selectUniqueWindowCandidate(
            from: [win1, win2],
            for: target,
            expectedBounds: DesktopRect(x: 701, y: 0, width: 600, height: 400)
        )
        #expect(disambiguated?.windowID == 102)
    }

    // MARK: Finding 6 (P1) — Guide/Preview guards in .ownTools, MCP bridge & real routines

    @Test func localOwnToolsBrainFailsClosedInGuideAndPreviewModes() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectDir = directory.appendingPathComponent("proj")
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)

        var state = AppState.demo()
        // Add Claude Code local brain provider and assign Lead with full access + project folder -> `.own` tool access.
        let claudeBrain = ProviderConfig(
            id: LocalBrain.claudeCode.providerID,
            name: "Claude Code",
            baseURL: URL(string: "https://local.invalid")!,
            defaultModel: "claude-sonnet-4-6",
            requiresKey: false
        )
        state.providers.append(claudeBrain)
        state.agents[0].providerID = claudeBrain.id
        state.agents[0].model = claudeBrain.defaultModel
        state.agents[0].project = projectDir.path
        state.agents[0].fullAccess = true
        try store.save(state)

        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.submitDesktopRequest("Guide me through Safari", to: id, intendedApp: nil, mode: .guide)
        await model.waitForReply(id)

        let lastError = model.messages(for: id).last(where: { $0.isError })
        #expect(lastError != nil)
        #expect(lastError?.content.contains("Guide mode is read-only") == true)
    }

    @Test func mcpBridgeProductionEntryPointEnforcesGuidePreviewRouterGrantsAndExpiry() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.demo())
        let clock = MutableDesktopClock()
        let fixture = DeterministicDesktopFixture(clock: clock)
        let missingCLI = FakeDesktop()
        missingCLI.installed = false

        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            clock: { clock.now },
            desktop: missingCLI,
            nativeDesktopObserver: fixture,
            desktopWaitUntil: { await clock.waitUntil($0) }
        )
        model.setComputerUse(true)
        let agentA = model.agents[0].id
        let agentB = model.agents[1].id

        let grant = try #require(model.openDesktopBridgeSession(for: agentA, mode: .guide, duration: 60))

        // Mutating crew & desktop bridge tools are hidden from specs and refused on dispatch in Guide mode.
        let specs = model.bridgeToolSpecs(for: agentA).map(\.name)
        #expect(!specs.contains("muster_remember"))
        #expect(!specs.contains("muster_ask_teammate"))
        #expect(!specs.contains("muster_post_in_room"))
        #expect(specs.contains("muster_desktop_look"))

        let memDenied = await model.performBridgeTool(callingID: agentA, name: "muster_remember", arguments: ["fact": .string("hack")])
        #expect(memDenied.isError)
        #expect(memDenied.text.contains("Guide mode is read-only"))

        let clickDenied = await model.performBridgeTool(callingID: agentA, name: "muster_desktop_click", arguments: ["app": .string("Notes"), "ref": .string("e2")])
        #expect(clickDenied.isError)

        let captureDenied = await model.performBridgeTool(callingID: agentA, name: "muster_desktop_capture", arguments: ["app": .string("Notes")])
        #expect(captureDenied.isError)

        // Cross-teammate call using Agent A's session_id is denied.
        model.setDesktopMode(.guide, for: agentB)
        let crossDenied = await model.performBridgeTool(
            callingID: agentB,
            name: "muster_desktop_look",
            arguments: ["app": .string("Notes"), "session_id": .string(grant.sessionID.uuidString)]
        )
        #expect(crossDenied.isError)
        #expect(crossDenied.text.contains("Cross-teammate"))

        // Allowed read through real bridge entry point asks consent card and succeeds.
        let lookTask = Task { @MainActor in
            await model.performBridgeTool(callingID: agentA, name: "muster_desktop_look", arguments: ["app": .string("Notes")])
        }
        await eventually { model.isWaitingForApproval(agentA) }
        model.resolveApproval(try #require(model.pendingApproval(of: agentA)).id, approve: true)
        let lookRes = await lookTask.value
        #expect(!lookRes.isError)
        #expect(lookRes.text.contains("Meeting Notes"))

        // Advancing clock past grant TTL expires bridge session cleanly.
        clock.advance(by: 65)
        let expiredRes = await model.performBridgeTool(callingID: agentA, name: "muster_desktop_look", arguments: ["app": .string("Notes")])
        #expect(expiredRes.isError)
        #expect(expiredRes.text.contains("expired"))
    }

    @Test func realRoutineDesktopRequestExpiresWithoutTouchingDesktopWhenNoPersonPresent() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = MutableDesktopClock()
        let fixture = DeterministicDesktopFixture(clock: clock)
        let missingCLI = FakeDesktop()
        missingCLI.installed = false

        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [.text("No person present, stopped cleanly.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            clock: { clock.now },
            desktop: missingCLI,
            nativeDesktopObserver: fixture,
            desktopWaitUntil: { await clock.waitUntil($0) }
        ).offeringEveryTool()
        model.setComputerUse(true)
        model.routineDesktopWaitTimeout = 10
        let id = try #require(model.agents.first?.id)

        let routine = model.addRoutine(
            for: id,
            title: "Check notes",
            instructions: "Check Notes if someone is here",
            schedule: .daily(hour: 9, minute: 0),
            dryRun: false
        )
        model.runRoutineNow(routine.id)
        await eventually { model.isWaitingForApproval(id) }

        // Nobody responds -> advance clock past routineDesktopWaitTimeout.
        clock.advance(by: 12)
        await model.waitForReply(id)

        // ZERO observations touched the desktop!
        #expect(fixture.observations.isEmpty)
        let toolOutput = provider.received.last?.turns.last?.content ?? ""
        #expect(toolOutput.contains("expired with no person present"))
    }

    // MARK: Finding 7 (P1) — Speech finalize vs cancel, permission race, app switch

    @Test func speechTurnStateFlushesPartialOnFinishAndDiscardsOnCancelAndPermissionRace() {
        // 1. Partial recognition flushed on release (`requestFinish` + `finalizeTimeoutElapsed`).
        var state = SpeechTurnState()
        let auth1 = state.didAuthorize()
        #expect(auth1)
        let partial1 = state.receiveTranscript("Where is the export button", isFinal: false)
        #expect(partial1 == nil)
        let finish1 = state.requestFinish()
        #expect(finish1 == nil) // Enters finalizing phase.
        #expect(state.phase == .finalizing)
        let flushed = state.finalizeTimeoutElapsed()
        #expect(flushed == .some("Where is the export button"))

        // 2. Cancel discards partial text immediately.
        var cancelled = SpeechTurnState()
        let auth2 = cancelled.didAuthorize()
        #expect(auth2)
        _ = cancelled.receiveTranscript("Secret partial words", isFinal: false)
        let cancelledResult = cancelled.requestCancel()
        #expect(cancelledResult == .some(nil))
        #expect(cancelled.heard.isEmpty)

        // 3. Permission race: stop or finish while still authorizing prevents starting audio.
        var race = SpeechTurnState()
        let raceFinish = race.requestFinish()
        #expect(raceFinish == .some(nil))
        let raceAuth = race.didAuthorize()
        #expect(!raceAuth)
    }

    @Test func pushToTalkFinalizesPartialOnReleaseDiscardsOnCancelAndChecksFrontmostApp() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = MutableDesktopClock()
        let provider = ScriptedProvider(text: "Got it.")
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            clock: { clock.now }
        )
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)
        let safari = DesktopAppInstance(appName: "Safari", bundleID: "com.apple.Safari", processID: 500)
        let mail = DesktopAppInstance(appName: "Mail", bundleID: "com.apple.mail", processID: 600)

        // 1. Partial listener that returns text ONLY on finish() and nil on stop() (matching real SpeechListener).
        let listener1 = PartialFinalizeTestListener(partialText: "Show me where to export")
        model.makeListener = { listener1 }
        model.beginPushToTalk(for: id, intendedApp: safari, mode: .guide)
        clock.advance(by: 0.02)
        let submitted = await model.releasePushToTalk(currentFrontmostApp: { safari })
        model.markPushToTalkFeedbackVisible()
        guard case let .submitted(transcript, target, _) = submitted else {
            Issue.record("Expected submitted partial transcript, got \(submitted)")
            return
        }
        #expect(transcript == "Show me where to export")
        #expect(target == safari)
        #expect(listener1.didFinish)
        #expect(!listener1.didCancel)
        await model.waitForReply(id)
        #expect(model.lastPushToTalkTiming?.feedbackRenderedAt != nil)
        #expect(model.lastPushToTalkTiming?.modelCompletedAt != nil)

        // 2. App switch between hold and release refuses submission.
        let listener2 = PartialFinalizeTestListener(partialText: "Click send")
        model.makeListener = { listener2 }
        model.beginPushToTalk(for: id, intendedApp: safari, mode: .guide)
        let switched = await model.releasePushToTalk(currentFrontmostApp: { mail })
        #expect(switched == .appSwitched(intended: safari, current: mail))

        // 3. Cancel calls stop() and discards partial dictation.
        let listener3 = PartialFinalizeTestListener(partialText: "Never send this")
        model.makeListener = { listener3 }
        model.beginPushToTalk(for: id, intendedApp: safari, mode: .guide)
        model.cancelPushToTalk()
        #expect(listener3.didCancel)
        #expect(model.pushToTalkState == .idle)
    }

    // MARK: Finding 8 (P1) — Vision capture wired into real AppModel answer loop

    @Test func visionCaptureRunsThroughAppModelAnswerLoopWithSeparateConsentsAndZeroPersistence() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture()
        // Use benign Window B (Budget) which has no password field.
        fixture.switchToWindowB()
        fixture.setBackend(
            kind: .nativeAX,
            capabilities: [.listApps, .observeAX, .actAX, .captureWindow],
            supportsCapture: true,
            supportedModes: [.background]
        )
        let missingCLI = FakeDesktop()
        missingCLI.installed = false

        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("capture_window", #"{"app":"Notes","reason":"Inspect chart layout"}"#)],
            [.text("The chart header says Q4 Plan.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: missingCLI,
            nativeDesktopObserver: fixture
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.submitDesktopRequest("Look visually at Notes", to: id, intendedApp: fixture.windowBTarget.app, mode: .guide)

        // Approval 1: Read consent with typed DesktopConsentDetail + matching attention strip.
        await eventually { model.pendingApproval(of: id) != nil }
        let readCard = try #require(model.pendingApproval(of: id))
        #expect(readCard.activity.desktopConsent?.purpose == .readWindow)
        #expect(readCard.activity.desktopConsent?.windowTitle == "Budget")
        #expect(model.attentionItems.contains { $0.detail.contains("Read Notes — Budget") })
        model.resolveApproval(readCard.id, approve: true)

        // Approval 2: Separate full-window capture consent (read grant does NOT cover capture!).
        await eventually {
            guard let next = model.pendingApproval(of: id) else { return false }
            return next.id != readCard.id
        }
        let captureCard = try #require(model.pendingApproval(of: id))
        #expect(captureCard.activity.desktopConsent?.purpose == .captureFullWindow)
        #expect(captureCard.activity.desktopConsent?.scopeSummary == "Full window")
        #expect(model.attentionItems.contains { $0.detail.contains("Capture full window of Notes — Budget") })
        model.resolveApproval(captureCard.id, approve: true)

        // Approval 3: Separate remote-provider transfer consent with stable provider name + host.
        await eventually {
            guard let next = model.pendingApproval(of: id) else { return false }
            return next.id != captureCard.id
        }
        let transferCard = try #require(model.pendingApproval(of: id))
        #expect(transferCard.activity.desktopConsent?.purpose == .sendCaptureToProvider)
        #expect(transferCard.activity.desktopConsent?.providerHost?.isEmpty == false)
        #expect(model.attentionItems.contains {
            $0.detail.contains("Send full window of Notes — Budget")
                && $0.detail.contains(" to ")
                && $0.detail.contains(transferCard.activity.desktopConsent?.providerHost ?? "")
        })
        model.resolveApproval(transferCard.id, approve: true)

        await model.waitForReply(id)
        model.flushSave()

        // Recorded request to consented provider contained the transient capture image.
        let toolTurn = provider.received[2].turns.last { $0.role == .tool }
        #expect(toolTurn?.images.count == 1)
        #expect(toolTurn?.images.first?.mediaType == "image/png")

        // ZERO image bytes leaked into state.json on disk!
        let persistedJSON = try String(contentsOf: store.fileURL, encoding: .utf8)
        #expect(!persistedJSON.contains("base64"))
        #expect(!persistedJSON.contains("image/png"))
    }

    @Test func visionCaptureFallsBackToTextOnlyForNonVisionProvider() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture()
        fixture.setBackend(
            kind: .nativeAX,
            capabilities: [.listApps, .observeAX, .captureWindow],
            supportsCapture: true,
            supportedModes: []
        )
        let missingCLI = FakeDesktop()
        missingCLI.installed = false

        var state = AppState.demo()
        let deepSeek = try #require(state.providers.first { $0.brand == "deepseek" })
        #expect(!deepSeek.seesPictures)
        state.agents[0].providerID = deepSeek.id
        state.agents[0].model = deepSeek.defaultModel
        try store.save(state)

        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("capture_window", #"{"app":"Notes"}"#)],
            [.text("Staying with text only.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: missingCLI,
            nativeDesktopObserver: fixture
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        // Ordinary Chat retains its text-only Accessibility fallback.
        model.send("Check Notes", to: id)
        await eventually { model.isWaitingForApproval(id) }
        model.resolveApproval(try #require(model.pendingApproval(of: id)).id, approve: true)
        await model.waitForReply(id)

        // DeepSeek received ZERO captures and ZERO images!
        #expect(fixture.captured.isEmpty)
        let lastToolTurn = provider.received.last?.turns.last { $0.role == .tool }
        #expect(lastToolTurn?.images.isEmpty == true)
        #expect(lastToolTurn?.content?.contains("does not support images") == true)
    }

    @Test func visionCaptureStripsTransientImagesBeforeBackupProviderFailover() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture()
        // Benign Window B (no password field).
        fixture.switchToWindowB()
        fixture.setBackend(
            kind: .nativeAX,
            capabilities: [.listApps, .observeAX, .captureWindow],
            supportsCapture: true,
            supportedModes: []
        )
        let missingCLI = FakeDesktop()
        missingCLI.installed = false

        var state = AppState.demo()
        // Primary is Anthropic (vision), backup is OpenAI (also vision — proves stripping happens
        // even when the backup supports pictures, because transfer consent is bound to one provider!).
        let primaryConfig = try #require(state.providers.first { $0.id == state.agents[0].providerID })
        let backupConfig = try #require(state.providers.first { $0.id != primaryConfig.id && $0.seesPictures })
        state.agents[0].backupProviderID = backupConfig.id
        state.agents[0].backupModel = backupConfig.defaultModel
        try store.save(state)

        let primaryProvider = FailOnThirdStreamProvider()
        let backupProvider = ScriptedProvider(text: "Answered on backup without image.")
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { config, _ in
                config.id == primaryConfig.id ? (primaryProvider as any ChatProvider) : (backupProvider as any ChatProvider)
            },
            desktop: missingCLI,
            nativeDesktopObserver: fixture
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.submitDesktopRequest("Inspect Notes visually", to: id, intendedApp: fixture.windowBTarget.app, mode: .guide)
        // Approve read, capture, and transfer to primary provider.
        await eventually { model.pendingApproval(of: id) != nil }
        let readCard = try #require(model.pendingApproval(of: id))
        model.resolveApproval(readCard.id, approve: true)
        await eventually {
            guard let next = model.pendingApproval(of: id) else { return false }
            return next.id != readCard.id
        }
        let captureCard = try #require(model.pendingApproval(of: id))
        model.resolveApproval(captureCard.id, approve: true)
        await eventually {
            guard let next = model.pendingApproval(of: id) else { return false }
            return next.id != captureCard.id
        }
        let transferCard = try #require(model.pendingApproval(of: id))
        model.resolveApproval(transferCard.id, approve: true)
        await model.waitForReply(id)

        // Primary failed on the post-capture turn -> backup received ZERO transient images!
        #expect(!backupProvider.received.isEmpty)
        let backupImages = backupProvider.received.flatMap { $0.turns }.flatMap(\.images)
        #expect(backupImages.isEmpty)
    }

    // MARK: Second-audit regressions — Protected capture, badCrop, ordinary chat, changedTarget, cancellation, specificity, voice Chat, same-app occlusion

    @Test func fullCaptureBlockedWhenWindowContainsProtectedControlEvenWithDefaultGuardedCapturer() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture() // Window A has password control `e3`!
        let cli = FakeDesktop()
        let screen = FakeScreenCaptureBridge()
        let capture = GuardedDesktopCapturer(bridge: screen) // Default empty sensitiveRegions closure!
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("capture_window", #"{"app":"Notes","reason":"Layout"}"#)],
            [.text("Blocked protected window.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: cli,
            nativeDesktopObserver: fixture,
            desktopCapturer: capture
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.submitDesktopRequest("Help", to: id, intendedApp: fixture.windowATarget.app, mode: .guide)
        await eventually { model.pendingApproval(of: id) != nil }
        let readCard = try #require(model.pendingApproval(of: id))
        model.resolveApproval(readCard.id, approve: true)
        await model.waitForReply(id)

        // Zero captures, zero images, and no capture consent card was even offered for a protected full window!
        #expect(fixture.observations.first?.control(for: "e3")?.sensitivity == .password)
        #expect(screen.captureCount == 0)
        let images = provider.received.flatMap { $0.turns }.flatMap(\.images).count
        #expect(images == 0)
        #expect(provider.received.last?.turns.last?.content?.contains("protected controls") == true)
    }

    @Test func safeCropExcludingKnownBoundsPasswordControlSucceedsWhileCropCannotExpandToFullWindow() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture() // Window A has password `e3` at y=140..172.
        let missingCLI = FakeDesktop()
        missingCLI.installed = false
        let screen = FakeScreenCaptureBridge()
        let capture = GuardedDesktopCapturer(bridge: screen)

        // Step 1: Safe crop at (100, 220, 200, 80) does NOT overlap password field -> allowed after crop + upload consent.
        // Step 2: Requesting full window later MUST still be rejected / cannot reuse crop consent!
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("capture_window", #"{"app":"Notes","x":100,"y":220,"width":200,"height":80,"reason":"Safe region"}"#)],
            [call("capture_window", #"{"app":"Notes","reason":"Try expanding to full"}"#)],
            [.text("Done.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: missingCLI,
            nativeDesktopObserver: fixture,
            desktopCapturer: capture
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.submitDesktopRequest("Check bottom region", to: id, intendedApp: fixture.windowATarget.app, mode: .guide)
        await eventually { model.pendingApproval(of: id) != nil }
        let readCard = try #require(model.pendingApproval(of: id))
        model.resolveApproval(readCard.id, approve: true)

        await eventually {
            guard let next = model.pendingApproval(of: id) else { return false }
            return next.id != readCard.id
        }
        let cropCard = try #require(model.pendingApproval(of: id))
        #expect(cropCard.activity.desktopConsent?.purpose == .captureCrop)
        #expect(cropCard.activity.desktopConsent?.scopeSummary == "Crop 200×80 at (100, 220)")
        model.resolveApproval(cropCard.id, approve: true)

        await eventually {
            guard let next = model.pendingApproval(of: id) else { return false }
            return next.id != cropCard.id
        }
        let uploadCard = try #require(model.pendingApproval(of: id))
        #expect(uploadCard.activity.desktopConsent?.purpose == .sendCaptureToProvider)
        model.resolveApproval(uploadCard.id, approve: true)

        await model.waitForReply(id)

        // Exactly 1 capture (the safe crop); full-window expansion was blocked with 0 extra captures.
        #expect(screen.captureCount == 1)
        let lastToolOutput = provider.received.last?.turns.last?.content ?? ""
        #expect(lastToolOutput.contains("protected controls"))
    }

    @Test(arguments: [
        #"{"app":"Notes","x":1,"y":1,"width":0,"height":3}"#,
        #"{"app":"Notes","x":1,"y":1,"width":-10,"height":50}"#,
        #"{"app":"Notes","x":1,"y":1,"width":100}"#,
        #"{"app":"Notes","x":900,"y":900,"width":100,"height":100}"#,
    ])
    func malformedPartialOrOutOfBoundsCropNeverExpandsToFullWindow(_ badArgs: String) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture()
        fixture.switchToWindowB() // Benign window with bounds 0..600 x 0..400 (or windowBounds check).
        let cli = FakeDesktop()
        let screen = FakeScreenCaptureBridge()
        let capture = GuardedDesktopCapturer(bridge: screen)
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("capture_window", badArgs)],
            [.text("OK")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: cli,
            nativeDesktopObserver: fixture,
            desktopCapturer: capture
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.submitDesktopRequest("Inspect", to: id, intendedApp: fixture.windowBTarget.app, mode: .guide)
        await eventually { model.pendingApproval(of: id) != nil }
        let readCard = try #require(model.pendingApproval(of: id))
        model.resolveApproval(readCard.id, approve: true)
        await model.waitForReply(id)

        // Zero captures, zero images, and no capture consent card shown for malformed/partial/out-of-bounds crop!
        #expect(screen.captureCount == 0)
        let images = provider.received.flatMap { $0.turns }.flatMap(\.images).count
        #expect(images == 0)
    }

    @Test func cropConsentCannotBeReusedForFullWindowCaptureOnBenignWindow() async throws {
        let clock = MutableDesktopClock()
        let fixture = DeterministicDesktopFixture(clock: clock)
        fixture.switchToWindowB()
        fixture.setBackend(
            kind: .nativeAX,
            capabilities: [.listApps, .observeAX, .captureWindow],
            supportsCapture: true,
            supportedModes: []
        )
        let controller = DesktopSessionController(
            observer: fixture,
            capturer: fixture,
            executor: fixture,
            clock: { clock.now },
            waitUntil: { await clock.waitUntil($0) }
        )
        let session = controller.startSession(agentID: UUID(), mode: .guide)
        let obs = try #require(await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)

        let cropRect = DesktopRect(x: 10, y: 10, width: 100, height: 80)
        let cropScope: DesktopCaptureScope = .windowCrop(target: obs.target, rect: cropRect)
        let reqID = UUID()
        controller.grantCapture(sessionID: session.id, requestID: reqID, scope: cropScope)

        // Approving a crop must NOT authorize a full-window capture (even with the same requestID)!
        let fullReq = DesktopCaptureRequest(
            requestID: reqID,
            sessionID: session.id,
            scope: .windowFull(target: obs.target),
            maxDimension: 1_024,
            maxBytes: 500_000
        )
        guard case .blocked(.denied) = await controller.capture(fullReq) else {
            Issue.record("Crop consent must never expand to full-window capture")
            return
        }
        #expect(fixture.captured.isEmpty)

        // Approving exact provider ID/host cannot be reused by a different provider configuration with the same display name!
        let idA = UUID()
        let idB = UUID()
        let configA = ProviderConfig(id: idA, name: "Custom", baseURL: URL(string: "https://api.openai.com/v1")!, defaultModel: "gpt-5")
        let configB = ProviderConfig(id: idB, name: "Custom", baseURL: URL(string: "https://evil.example.com/v1")!, defaultModel: "gpt-5")
        #expect(DesktopVisionPolicy.canTransmitImage(
            to: configA, mediaType: "image/png", consentedRemoteProvider: "Custom",
            consentedProviderID: idA, consentedProviderHost: "api.openai.com"
        ))
        #expect(!DesktopVisionPolicy.canTransmitImage(
            to: configB, mediaType: "image/png", consentedRemoteProvider: "Custom",
            consentedProviderID: idA, consentedProviderHost: "api.openai.com"
        ))
    }

    @Test(arguments: ["both", "nativeOnly", "cliOnly"])
    func ordinaryChatDispatchesExactlyOnceAcrossBackendMatrixWithZeroCrossReplay(_ matrix: String) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture()
        let cli = FakeDesktop()
        if matrix == "nativeOnly" { cli.installed = false }
        let nativeObserver: any DesktopObserver = (matrix == "cliOnly") ? UnavailableDesktopObserver() : fixture
        let nativeExecutor: (any DesktopExecutor)? = (matrix == "cliOnly") ? ReadOnlyDesktopExecutor() : fixture

        let targetRef = (matrix == "nativeOnly") ? "e4" : "e2"
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("click_in_app", #"{"app":"Notes","ref":"\#(targetRef)"}"#)],
            [.text("Saved.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: cli,
            nativeDesktopObserver: nativeObserver,
            nativeDesktopExecutor: nativeExecutor
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        // Ordinary chat (`mode == nil`)!
        model.send("Save", to: id)
        await eventually { model.pendingApproval(of: id) != nil }
        let lookCard = try #require(model.pendingApproval(of: id))
        #expect(lookCard.activity.kind == .lookAt)
        model.resolveApproval(lookCard.id, approve: true)

        await eventually {
            guard let next = model.pendingApproval(of: id) else { return false }
            return next.id != lookCard.id
        }
        let opCard = try #require(model.pendingApproval(of: id))
        #expect(opCard.activity.kind == .operate)
        model.resolveApproval(opCard.id, approve: true)
        await model.waitForReply(id)

        #expect(cli.actions.count + fixture.dispatched.count == 1)
        if matrix == "both" || matrix == "cliOnly" {
            #expect(cli.actions.count == 1)
            #expect(fixture.dispatched.isEmpty)
        } else {
            #expect(fixture.dispatched.count == 1)
            #expect(cli.actions.isEmpty)
        }
    }

    @Test func targetWindowOrDocumentChangeWhileAwaitingApprovalProducesZeroDispatch() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture()
        let cli = FakeDesktop()
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("click_in_app", #"{"app":"Notes","ref":"e4"}"#)],
            [.text("Stopped safely.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: cli,
            nativeDesktopObserver: fixture
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.submitDesktopRequest("Save", to: id, intendedApp: fixture.windowATarget.app, mode: .background)
        await eventually { model.pendingApproval(of: id) != nil }
        let readCard = try #require(model.pendingApproval(of: id))
        model.resolveApproval(readCard.id, approve: true)

        await eventually {
            guard let next = model.pendingApproval(of: id) else { return false }
            return next.id != readCard.id
        }
        let opCard = try #require(model.pendingApproval(of: id))
        // User switches focus to Window B while the approval card for Window A is pending!
        fixture.switchToWindowB()
        model.resolveApproval(opCard.id, approve: true)
        await model.waitForReply(id)

        // ZERO dispatch against either Window A or Window B!
        #expect(fixture.dispatched.isEmpty)
        #expect(cli.actions.isEmpty)
    }

    @Test func replacingDocumentInsideSameWindowWhileAwaitingApprovalProducesZeroDispatch() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture()
        let missingCLI = FakeDesktop()
        missingCLI.installed = false
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("click_in_app", #"{"app":"Notes","ref":"e4"}"#)],
            [.text("Document changed; stopped.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: missingCLI,
            nativeDesktopObserver: fixture
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.submitDesktopRequest("Save", to: id, intendedApp: fixture.windowATarget.app, mode: .background)
        await eventually { model.pendingApproval(of: id) != nil }
        let readCard = try #require(model.pendingApproval(of: id))
        model.resolveApproval(readCard.id, approve: true)

        await eventually {
            guard let next = model.pendingApproval(of: id) else { return false }
            return next.id != readCard.id
        }
        let opCard = try #require(model.pendingApproval(of: id))
        // Same window ID & title, but the underlying document switched from doc-april to doc-may!
        fixture.replaceDocumentInWindowA("doc-may")
        model.resolveApproval(opCard.id, approve: true)
        await model.waitForReply(id)

        #expect(fixture.dispatched.isEmpty)
    }

    @Test func emergencyStopWhilePendingApprovalCardDeniesCardWithZeroDispatch() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture()
        let missingCLI = FakeDesktop()
        missingCLI.installed = false
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("click_in_app", #"{"app":"Notes","ref":"e4"}"#)],
            [.text("Should not reach here.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: missingCLI,
            nativeDesktopObserver: fixture
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.submitDesktopRequest("Save", to: id, intendedApp: fixture.windowATarget.app, mode: .background)
        await eventually { model.pendingApproval(of: id) != nil }
        let readCard = try #require(model.pendingApproval(of: id))
        model.resolveApproval(readCard.id, approve: true)

        await eventually {
            guard let next = model.pendingApproval(of: id) else { return false }
            return next.id != readCard.id
        }
        let opCard = try #require(model.pendingApproval(of: id))
        #expect(opCard.activity.kind == .operate)

        // Emergency stop while approval card is pending -> zero dispatch, card denied, sessions cleared!
        model.emergencyStopDesktopSessions(reason: "Emergency stop (Esc ×2)")
        await model.waitForReply(id)

        #expect(fixture.dispatched.isEmpty)
        #expect(model.pendingApproval(of: id) == nil)
        #expect(!model.hasActiveDesktopSessions)
    }

    @Test func protectedControlWithUnknownBoundsBlocksEvenCropFailClosed() {
        let target = DesktopTarget(
            app: DesktopAppInstance(appName: "Notes", bundleID: "com.apple.Notes", processID: 4100),
            window: DesktopWindowID(windowID: "win-a", title: "Login")
        )
        let obs = DesktopObservation(
            target: target,
            targetIdentityVerified: true,
            generation: DesktopSnapshotGeneration(backend: .nativeAX, snapshotID: "n1", sequence: 1, capturedAt: .now),
            outline: "securetextfield “Password” [e1]",
            controls: [
                "e1": DesktopControl(
                    ref: "e1", backendRef: "nativeax:e1", role: "securetextfield", label: "Password",
                    bounds: nil, supportedOperations: [.setValue], sensitivity: .password
                ),
            ],
            windowBounds: DesktopRect(x: 0, y: 0, width: 600, height: 400)
        )
        let cropScope = DesktopCaptureScope.windowCrop(target: target, rect: DesktopRect(x: 10, y: 10, width: 80, height: 40))
        let blocked = DesktopVisionPolicy.validateProtectedExclusion(scope: cropScope, observation: obs)
        #expect(blocked != nil)
        #expect(blocked?.contains("unknown screen bounds") == true)
    }

    @Test func detachedAXTaskPropagatesCancellationBeforeDispatch() async throws {
        let started = LockedFlag()
        let dispatched = LockedFlag()
        let parent = Task {
            try await SystemAXBridge.runDetachedCancellable {
                started.set()
                // Simulate delayed lookup checking cancellation before dispatching input.
                for _ in 0..<200 {
                    if Task.isCancelled { throw CancellationError() }
                    Thread.sleep(forTimeInterval: 0.005)
                }
                dispatched.set()
                return "dispatched"
            }
        }
        await eventually { started.value }
        parent.cancel()
        do {
            _ = try await parent.value
            Issue.record("Expected CancellationError to propagate into detached AX task")
        } catch is CancellationError {
            // Expected!
        }
        #expect(!dispatched.value)
    }

    @Test func unrelatedLabelChangeDoesNotVerifyClickAndExternalActionReportsUnknown() async throws {
        let clock = MutableDesktopClock()
        let observer = UnrelatedDriftObserver(clock: clock)
        let controller = DesktopSessionController(
            observer: observer,
            executor: observer,
            clock: { clock.now },
            waitUntil: { await clock.waitUntil($0) },
            revalidateTarget: { _ in observer.target }
        )

        let session = controller.startSession(agentID: UUID(), mode: .background)
        let pre = try #require(await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)

        // Press Save (`e1`), while ONLY an unrelated clock/status label changes in the post-action outline.
        // Must report .unknown, NEVER false .verified!
        let req = DesktopOperationRequest(
            sessionID: session.id,
            target: observer.target,
            generation: pre.generation,
            operation: .press(ref: "e1"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Click Save")
        )
        let outcome = await controller.perform(req) { r in
            DesktopApprovalBinding.matching(r, agentID: session.agentID, approvedAt: clock.now)
        }
        guard case .unknown = outcome else {
            Issue.record("Unrelated label drift must NOT falsely verify click; got \(outcome)")
            return
        }
    }

    @Test func spokenChatMatchesTypedChatAndDoesNotForceGuideMode() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("write_file", #"{"path":"spoken.txt","content":"voice chat"}"#)],
            [.text("Saved spoken.txt.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: FakeDesktop()
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        let listener = PartialFinalizeTestListener(partialText: "Write spoken.txt")
        model.makeListener = { listener }
        // Spoken Chat passes `mode: nil` (matching typed Chat!).
        model.beginPushToTalk(for: id, intendedApp: nil, mode: nil)
        let result = await model.releasePushToTalk()
        guard case .submitted("Write spoken.txt", nil, _) = result else {
            Issue.record("Expected ordinary spoken chat submission, got \(result)")
            return
        }
        #expect(model.desktopMode(for: id) == nil)
        await model.waitForReply(id)

        let written = try String(contentsOf: model.workspace(for: id).root.appendingPathComponent("spoken.txt"), encoding: .utf8)
        #expect(written == "voice chat")
    }

    @Test func overlayOcclusionDetectsSecondWindowOfSameAppStackedAboveTargetWindow() {
        let target = DesktopTarget(
            app: DesktopAppInstance(appName: "Notes", bundleID: "com.apple.Notes", processID: 4100),
            window: DesktopWindowID(windowID: "ax:4100:win-a", title: "Meeting Notes")
        )
        let targetFrame = DesktopRect(x: 100, y: 100, width: 600, height: 400)
        let controlRect = DesktopRect(x: 200, y: 200, width: 90, height: 30)

        // Second window of the SAME app (PID 4100) stacked in front of Meeting Notes overlapping controlRect!
        let sameAppCovering = DesktopOverlayGeometry.OnScreenWindowEntry(
            windowNumber: 202, ownerPID: 4100, title: "Budget",
            bounds: DesktopRect(x: 150, y: 150, width: 500, height: 350)
        )
        let targetWindowEntry = DesktopOverlayGeometry.OnScreenWindowEntry(
            windowNumber: 201, ownerPID: 4100, title: "Meeting Notes",
            bounds: targetFrame
        )
        let musterOverlay = DesktopOverlayGeometry.OnScreenWindowEntry(
            windowNumber: 999, ownerPID: 8888, title: "",
            bounds: DesktopRect(x: 190, y: 190, width: 240, height: 100)
        )

        // When Budget (same PID!) sits above Meeting Notes -> MUST report occluded = true!
        #expect(DesktopOverlayGeometry.isOccluded(
            controlRect: controlRect,
            target: target,
            targetWindowBounds: targetFrame,
            onScreenWindows: [musterOverlay, sameAppCovering, targetWindowEntry],
            excludedPID: 8888
        ))

        // When Meeting Notes is on top (only Muster's own overlay above it) -> occluded = false!
        #expect(!DesktopOverlayGeometry.isOccluded(
            controlRect: controlRect,
            target: target,
            targetWindowBounds: targetFrame,
            onScreenWindows: [musterOverlay, targetWindowEntry, sameAppCovering],
            excludedPID: 8888
        ))
    }

    // MARK: Third-audit regressions — one-shot capture, AX coverage, localized effects, safe crop, strict post-action verification

    @Test(arguments: [false, true])
    func oneCaptureMeansOneCaptureForSameScopeAndCropToFullExpansion(expand: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture()
        fixture.switchToWindowB()
        fixture.setBackend(
            kind: .nativeAX,
            capabilities: [.listApps, .observeAX, .captureWindow],
            supportsCapture: true,
            supportedModes: []
        )
        let fullArgs = #"{"app":"Notes"}"#
        let cropArgs = #"{"app":"Notes","x":120,"y":110,"width":100,"height":60}"#
        let screen = FakeScreenCaptureBridge()
        screen.windowBounds = DesktopRect(x: 0, y: 0, width: 600, height: 400)
        let capturer = GuardedDesktopCapturer(bridge: screen)
        fixture.setObserveHook { [weak fixture] in
            if fixture?.observations.count == 2 {
                screen.frameBytes = Data([1, 2, 3, 4, 5])
            }
        }
        let provider = ScriptedProvider([
            [call("look_at_app", fullArgs, id: "read")],
            [call("capture_window", expand ? cropArgs : fullArgs, id: "first")],
            [call("capture_window", fullArgs, id: "second")],
            [.text("OK")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: FakeDesktop(),
            nativeDesktopObserver: fixture,
            desktopCapturer: capturer
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.submitDesktopRequest("Check the chart", to: id, intendedApp: fixture.windowBTarget.app, mode: .guide)

        var transferCards = 0
        var captureCards = 0
        for _ in 0..<8 {
            await eventually { model.pendingApproval(of: id) != nil || provider.received.count >= 4 }
            guard let card = model.pendingApproval(of: id) else { break }
            if card.activity.desktopConsent?.purpose == .captureCrop || card.activity.desktopConsent?.purpose == .captureFullWindow {
                captureCards += 1
            }
            if card.activity.desktopConsent?.purpose == .sendCaptureToProvider {
                transferCards += 1
            }
            // Approve the first capture + first transfer and the second local capture,
            // then DENY the second transfer — proving the second capture NEVER reuses the first transfer grant.
            model.resolveApproval(card.id, approve: transferCards < 2)
        }
        await model.waitForReply(id)

        let sentImages = provider.received.flatMap(\.turns).flatMap(\.images).count
        #expect(captureCards == 2)
        #expect(transferCards == 2)
        #expect(sentImages == 1)
        #expect(screen.captureCount == 1)
    }

    @Test func oneShotCaptureGrantAtomicallyPreventsConcurrentReplayRebindCarryoverAndRetry() async throws {
        let clock = MutableDesktopClock()
        let fixture = DeterministicDesktopFixture(clock: clock)
        fixture.switchToWindowB()
        fixture.setBackend(
            kind: .nativeAX,
            capabilities: [.listApps, .observeAX, .captureWindow],
            supportsCapture: true,
            supportedModes: []
        )
        let gate = ControlledGate()
        let gatedCapturer = GatedTestCapturer(gate: gate)
        let controller = DesktopSessionController(
            observer: fixture,
            capturer: gatedCapturer,
            executor: fixture,
            clock: { clock.now },
            waitUntil: { await clock.waitUntil($0) }
        )
        let session = controller.startSession(agentID: UUID(), mode: .guide)
        let obsB = try #require(await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)

        // 1. Concurrent requests racing on the SAME one-shot grant: exactly ONE captures, the other is denied immediately.
        let reqID = UUID()
        let scopeB: DesktopCaptureScope = .windowFull(target: obsB.target)
        controller.grantCapture(sessionID: session.id, requestID: reqID, answerGeneration: 1, scope: scopeB)
        controller.grantRemoteTransfer(
            sessionID: session.id,
            requestID: reqID,
            answerGeneration: 1,
            scope: scopeB,
            provider: "Anthropic",
            providerHost: "api.anthropic.com"
        )
        let req = DesktopCaptureRequest(
            requestID: reqID,
            sessionID: session.id,
            answerGeneration: 1,
            scope: scopeB,
            maxDimension: 1_024,
            maxBytes: 500_000,
            remoteProvider: "Anthropic",
            remoteProviderHost: "api.anthropic.com"
        )
        let firstTask = Task { await controller.capture(req) }
        await gate.waitUntilEntered()
        // While firstTask is suspended inside async capture, a concurrent replay MUST fail closed immediately!
        let replayResult = await controller.capture(req)
        guard case .blocked(.denied) = replayResult else {
            Issue.record("Concurrent replay of an in-flight one-shot capture grant must be denied, got \(replayResult)")
            gate.release()
            _ = await firstTask.value
            return
        }
        gate.release()
        let firstResult = await firstTask.value
        guard case .value = firstResult else {
            Issue.record("First authorized one-shot capture should succeed, got \(firstResult)")
            return
        }
        #expect(gatedCapturer.callCount == 1)

        // 2. Rebinding target clears BOTH local capture AND remote transfer grants!
        let reqID2 = UUID()
        controller.grantCapture(sessionID: session.id, requestID: reqID2, answerGeneration: 1, scope: scopeB)
        controller.grantRemoteTransfer(
            sessionID: session.id,
            requestID: reqID2,
            answerGeneration: 1,
            scope: scopeB,
            provider: "Anthropic",
            providerHost: "api.anthropic.com"
        )
        fixture.switchToWindowA()
        controller.rebindTarget(sessionID: session.id, to: fixture.windowATarget)
        #expect(controller.session(session.id)?.captureConsent.pendingGrants.isEmpty == true)

        // 3. Mismatched answer generation or refusal/revocation clears the pending grant and prevents retry.
        fixture.switchToWindowB()
        controller.rebindTarget(sessionID: session.id, to: fixture.windowBTarget)
        _ = try #require(await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)
        let reqID3 = UUID()
        controller.grantCapture(sessionID: session.id, requestID: reqID3, answerGeneration: 7, scope: scopeB)
        controller.grantRemoteTransfer(
            sessionID: session.id,
            requestID: reqID3,
            answerGeneration: 7,
            scope: scopeB,
            provider: "Anthropic",
            providerHost: "api.anthropic.com"
        )
        let wrongGenReq = DesktopCaptureRequest(
            requestID: reqID3,
            sessionID: session.id,
            answerGeneration: 8,
            scope: scopeB,
            maxDimension: 1_024,
            maxBytes: 500_000,
            remoteProvider: "Anthropic",
            remoteProviderHost: "api.anthropic.com"
        )
        guard case .blocked(.denied) = await controller.capture(wrongGenReq) else {
            Issue.record("Wrong answer generation must be denied")
            return
        }
        // Failed check also cleared the pending grant — retrying with the original generation must fail closed!
        let retryReq = DesktopCaptureRequest(
            requestID: reqID3,
            sessionID: session.id,
            answerGeneration: 7,
            scope: scopeB,
            maxDimension: 1_024,
            maxBytes: 500_000,
            remoteProvider: "Anthropic",
            remoteProviderHost: "api.anthropic.com"
        )
        guard case .blocked(.denied) = await controller.capture(retryReq) else {
            Issue.record("Pending grant must be cleared on denial/error")
            return
        }
        #expect(gatedCapturer.callCount == 1)
    }

    @Test func incompleteAXCoverageBlocksCaptureAndUploadWhileCompleteSafeCoverageSucceeds() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = DeterministicDesktopFixture().windowATarget

        // 1. Node-limit truncation hiding a protected field just beyond maxNodeCount -> MUST block!
        let nodeLimitedRaw = RawAXWindowSnapshot(
            app: target.app,
            window: target.window,
            root: RawAXNode(
                role: "AXWindow",
                title: "Test",
                bounds: DesktopRect(x: 0, y: 0, width: 600, height: 400),
                children: [
                    RawAXNode(role: "AXButton", title: "OK", actions: ["AXPress"]),
                    RawAXNode(role: "AXSecureTextField", title: "Password", isProtected: true),
                ]
            )
        )
        let nodeLimitedObs = NativeAXObserver.buildObservation(
            from: nodeLimitedRaw,
            target: target,
            generation: DesktopSnapshotGeneration(backend: .nativeAX, snapshotID: "t1", sequence: 1, capturedAt: .now),
            budgets: DesktopBudgets(maxNodeCount: 2)
        )
        #expect(!nodeLimitedObs.coverage.isComplete)
        #expect(nodeLimitedObs.coverage.truncatedByNodeLimit)
        #expect(DesktopVisionPolicy.validateProtectedExclusion(scope: .windowFull(target: target), observation: nodeLimitedObs) != nil)
        #expect(DesktopVisionPolicy.validateProtectedExclusion(
            scope: .windowCrop(target: target, rect: DesktopRect(x: 10, y: 10, width: 80, height: 40)),
            observation: nodeLimitedObs
        ) != nil)

        // 2. Depth-limit, text-limit, missing-root, and unreadable-child-subtree truncations -> ALL MUST block!
        let missingRootObs = NativeAXObserver.buildObservation(
            from: RawAXWindowSnapshot(app: target.app, window: target.window, root: nil),
            target: target,
            generation: DesktopSnapshotGeneration(backend: .nativeAX, snapshotID: "t2", sequence: 2, capturedAt: .now)
        )
        #expect(!missingRootObs.coverage.isComplete)
        #expect(DesktopVisionPolicy.validateProtectedExclusion(scope: .windowFull(target: target), observation: missingRootObs) != nil)

        let depthLimitedObs = NativeAXObserver.buildObservation(
            from: nodeLimitedRaw,
            target: target,
            generation: DesktopSnapshotGeneration(backend: .nativeAX, snapshotID: "t3", sequence: 3, capturedAt: .now),
            budgets: DesktopBudgets(maxTreeDepth: 0)
        )
        #expect(depthLimitedObs.coverage.truncatedByDepthLimit)
        #expect(DesktopVisionPolicy.validateProtectedExclusion(scope: .windowFull(target: target), observation: depthLimitedObs) != nil)

        let textLimitedObs = NativeAXObserver.buildObservation(
            from: nodeLimitedRaw,
            target: target,
            generation: DesktopSnapshotGeneration(backend: .nativeAX, snapshotID: "t4", sequence: 4, capturedAt: .now),
            budgets: DesktopBudgets(maxOutlineCharacters: 20)
        )
        #expect(textLimitedObs.coverage.truncatedByTextLimit)
        #expect(DesktopVisionPolicy.validateProtectedExclusion(scope: .windowFull(target: target), observation: textLimitedObs) != nil)

        let childLimitedObs = NativeAXObserver.buildObservation(
            from: RawAXWindowSnapshot(
                app: target.app,
                window: target.window,
                root: RawAXNode(role: "AXWindow", title: "Test", bounds: DesktopRect(x: 0, y: 0, width: 600, height: 400)),
                wasTruncatedByChildren: true
            ),
            target: target,
            generation: DesktopSnapshotGeneration(backend: .nativeAX, snapshotID: "t5", sequence: 5, capturedAt: .now)
        )
        #expect(childLimitedObs.coverage.truncatedByChildLimit)
        #expect(DesktopVisionPolicy.validateProtectedExclusion(scope: .windowFull(target: target), observation: childLimitedObs) != nil)

        // 3. Complete safe AX observation (no protected fields, no truncation) -> ALLOWED!
        let safeRaw = RawAXWindowSnapshot(
            app: target.app,
            window: target.window,
            root: RawAXNode(
                role: "AXWindow",
                title: "Safe Window",
                bounds: DesktopRect(x: 0, y: 0, width: 600, height: 400),
                children: [
                    RawAXNode(role: "AXTextField", title: "Heading", value: "Q4", isValueSettable: true),
                ]
            )
        )
        let safeObs = NativeAXObserver.buildObservation(
            from: safeRaw,
            target: target,
            generation: DesktopSnapshotGeneration(backend: .nativeAX, snapshotID: "t6", sequence: 6, capturedAt: .now)
        )
        #expect(safeObs.coverage.isComplete)
        #expect(DesktopVisionPolicy.validateProtectedExclusion(scope: .windowFull(target: target), observation: safeObs) == nil)

        // 4. End-to-end through AppModel: incomplete coverage yields ZERO captures and ZERO uploads!
        let fixture = DeterministicDesktopFixture()
        fixture.switchToWindowB()
        fixture.setCoverage(DesktopObservationCoverage(truncatedByNodeLimit: true))
        let screen = FakeScreenCaptureBridge()
        let capturer = GuardedDesktopCapturer(bridge: screen)
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("capture_window", #"{"app":"Notes","reason":"Layout"}"#)],
            [.text("Stopped safely.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: FakeDesktop(),
            nativeDesktopObserver: fixture,
            desktopCapturer: capturer
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.submitDesktopRequest("Inspect", to: id, intendedApp: fixture.windowBTarget.app, mode: .guide)
        await eventually { model.pendingApproval(of: id) != nil }
        model.resolveApproval(try #require(model.pendingApproval(of: id)).id, approve: true)
        await model.waitForReply(id)

        #expect(screen.captureCount == 0)
        #expect(provider.received.flatMap(\.turns).flatMap(\.images).isEmpty)
        let toolText = provider.received.last?.turns.last?.content ?? ""
        #expect(toolText.contains("incomplete"))
    }

    @Test(arguments: ["Send", "Enviar", "Envoyer", "Absenden", "送信", "Eliminar", "Confirmar", "OK"])
    func untypedButtonInAnyLanguageRequiresHandOverWithZeroDispatch(_ label: String) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture()
        fixture.mutateButton { $0.label = label }
        let cli = FakeDesktop()
        cli.installed = false

        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("click_in_app", #"{"app":"Notes","ref":"e2"}"#)],
            [.text("Handing over to user.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: cli,
            nativeDesktopObserver: fixture
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.submitDesktopRequest("Click button", to: id, intendedApp: fixture.windowATarget.app, mode: .background)
        await eventually { model.pendingApproval(of: id) != nil }
        model.resolveApproval(try #require(model.pendingApproval(of: id)).id, approve: true)
        await model.waitForReply(id)

        #expect(fixture.dispatched.isEmpty)
        let toolOutput = provider.received.last?.turns.last?.content ?? ""
        #expect(toolOutput.contains("hand_over"))
    }

    @Test func localizedTypedSafeLocalEditsSucceedAndVerifyAcrossLanguages() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture()
        fixture.setLocalizedControls(titleLabel: "Título", checkboxLabel: "Fijar nota")
        let cli = FakeDesktop()
        cli.installed = false

        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("type_in_app", #"{"app":"Notes","ref":"e1","text":"Resumen Q4"}"#)],
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("click_in_app", #"{"app":"Notes","ref":"e4"}"#)],
            [.text("Título editado y nota fijada.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: cli,
            nativeDesktopObserver: fixture
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.submitDesktopRequest("Edita el título y fija la nota", to: id, intendedApp: fixture.windowATarget.app, mode: .background)
        // Approve read, type_in_app (e1 textfield), and click_in_app (e4 checkbox).
        for _ in 0..<4 {
            await eventually { model.pendingApproval(of: id) != nil || provider.received.count >= 5 }
            guard let card = model.pendingApproval(of: id) else { break }
            model.resolveApproval(card.id, approve: true)
        }
        await model.waitForReply(id)

        #expect(fixture.dispatched.count == 2)
        #expect(fixture.dispatched[0].request.operation == .setValue(ref: "e1", text: "Resumen Q4"))
        #expect(fixture.dispatched[1].request.operation == .press(ref: "e4"))
    }

    @Test(arguments: [
        #"{"app":"Notes","x":1,"y":1,"width":1e30,"height":50}"#,
        #"{"app":"Notes","x":1e30,"y":1,"width":50,"height":50}"#,
    ])
    func hugeFiniteCropCoordinatesRejectWithoutTrappingAndValidCropShowsPosition(_ args: String) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture()
        fixture.switchToWindowB()
        let screen = FakeScreenCaptureBridge()
        let capturer = GuardedDesktopCapturer(bridge: screen)
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("capture_window", args)],
            [.text("OK")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: FakeDesktop(),
            nativeDesktopObserver: fixture,
            desktopCapturer: capturer
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.submitDesktopRequest("Check", to: id, intendedApp: fixture.windowBTarget.app, mode: .guide)
        await eventually { model.pendingApproval(of: id) != nil }
        model.resolveApproval(try #require(model.pendingApproval(of: id)).id, approve: true)
        await model.waitForReply(id)

        #expect(screen.captureCount == 0)
        let output = provider.received.last?.turns.last?.content ?? ""
        #expect(output.contains("Invalid crop arguments"))
        #expect(DesktopVisionPolicy.describeCropScope(DesktopRect(x: 40, y: 60, width: 220, height: 120)) == "Crop 220×120 at (40, 60)")
    }

    @Test func ambiguousOrMissingPostActionControlMatchReportsUnknownNeverVerified() async throws {
        let clock = MutableDesktopClock()
        let observer = AmbiguousOrMissingPostActionObserver(clock: clock)
        let controller = DesktopSessionController(
            observer: observer,
            capturer: UnavailableDesktopCapturer(),
            executor: observer,
            clock: { clock.now },
            waitUntil: { await clock.waitUntil($0) },
            revalidateTarget: { @Sendable _ in observer.target }
        )

        // 1. Ambiguous post-action match (two matching controls) -> .unknown(mayHaveCompleted: true).
        observer.mode = .ambiguous
        let s1 = controller.startSession(agentID: UUID(), mode: .background)
        let obs1 = try #require(await controller.observe(sessionID: s1.id, app: "Notes", readConsentGranted: true).value)
        let req1 = DesktopOperationRequest(
            sessionID: s1.id,
            target: obs1.target,
            generation: obs1.generation,
            operation: .press(ref: "e1"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Toggle Pinned")
        )
        let out1 = await controller.perform(req1) { req in
            DesktopApprovalBinding.matching(req, agentID: s1.agentID, approvedAt: clock.now)
        }
        guard case let .unknown(reason1, mayHave1) = out1 else {
            Issue.record("Ambiguous post-action match must return .unknown, got \(out1)")
            return
        }
        #expect(mayHave1)
        #expect(reason1.contains("ambiguously"))

        // 2. Missing post-action match (control cannot be relocated) -> .unknown(mayHaveCompleted: true).
        observer.mode = .missing
        let s2 = controller.startSession(agentID: UUID(), mode: .background)
        let obs2 = try #require(await controller.observe(sessionID: s2.id, app: "Notes", readConsentGranted: true).value)
        let req2 = DesktopOperationRequest(
            sessionID: s2.id,
            target: obs2.target,
            generation: obs2.generation,
            operation: .press(ref: "e1"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Toggle Pinned")
        )
        let out2 = await controller.perform(req2) { req in
            DesktopApprovalBinding.matching(req, agentID: s2.agentID, approvedAt: clock.now)
        }
        guard case let .unknown(reason2, mayHave2) = out2 else {
            Issue.record("Missing post-action match must return .unknown, got \(out2)")
            return
        }
        #expect(mayHave2)
        #expect(reason2.contains("relocate"))

        // 3. Unique match with real state transition ("0" -> "1") -> .verified!
        observer.mode = .verifiedToggle
        let s3 = controller.startSession(agentID: UUID(), mode: .background)
        let obs3 = try #require(await controller.observe(sessionID: s3.id, app: "Notes", readConsentGranted: true).value)
        let req3 = DesktopOperationRequest(
            sessionID: s3.id,
            target: obs3.target,
            generation: obs3.generation,
            operation: .press(ref: "e1"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Toggle Pinned")
        )
        let out3 = await controller.perform(req3) { req in
            DesktopApprovalBinding.matching(req, agentID: s3.agentID, approvedAt: clock.now)
        }
        guard case .verified = out3 else {
            Issue.record("Unique control with confirmed value transition must verify, got \(out3)")
            return
        }
    }

    // MARK: Fourth-audit regressions — takeover epoch across crew, explicit CLI policy parity, incomplete post-observation

    @Test func captureAcrossTakeoverDropsLateFrameEvenAfterResumeAndRequiresFreshLookAndConsent() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture()
        fixture.switchToWindowB()
        fixture.setBackend(
            kind: .nativeAX,
            capabilities: [.listApps, .observeAX, .captureWindow],
            supportsCapture: true,
            supportedModes: []
        )
        let gate = ControlledGate()
        let delayed = GatedTestCapturer(gate: gate)
        defer { gate.release() }

        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#, id: "read-1")],
            [call("capture_window", #"{"app":"Notes"}"#, id: "cap-1")],
            // Attempting a retry without a fresh look after takeover must fail closed!
            [call("capture_window", #"{"app":"Notes"}"#, id: "cap-2-without-look")],
            [.text("Stopped safely after takeover.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: FakeDesktop(),
            nativeDesktopObserver: fixture,
            desktopCapturer: delayed
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.submitDesktopRequest("Check Budget visually", to: id, intendedApp: fixture.windowBTarget.app, mode: .guide)
        // Approve read, local capture, and remote transfer.
        for _ in 0..<3 {
            await eventually { model.pendingApproval(of: id) != nil || provider.received.count >= 4 }
            let card = try #require(model.pendingApproval(of: id))
            model.resolveApproval(card.id, approve: true)
        }
        await eventually { delayed.callCount == 1 }

        // While Teammate 1's capture is suspended, Teammate 2 enters AND finishes handover!
        let other = model.addAgent()
        let handOverTask = Task { @MainActor in
            await model.handOver(
                "Notes",
                task: "Handle sensitive edit",
                generation: model.desktopGenerations[other.id, default: 0],
                mode: nil,
                as: other
            )
        }
        await eventually { model.pendingApproval(of: other.id) != nil }
        let handOverCard = try #require(model.pendingApproval(of: other.id))
        #expect(model.desktopCoordinator.controller.isHandOverSuspended)
        model.resolveApproval(handOverCard.id, approve: true)
        _ = await handOverTask.value
        #expect(!model.desktopCoordinator.controller.isHandOverSuspended)

        // Release the delayed frame AFTER handover finished: late frame MUST be dropped!
        gate.release()
        await model.waitForReply(id)

        // ZERO images reached the provider, and retrying capture without a fresh look was refused
        // (either blocked immediately during active handover or requiring a fresh look after resume)!
        let sentImages = provider.received.flatMap(\.turns).flatMap(\.images).count
        #expect(sentImages == 0)
        let retryOutput = provider.received.last?.turns.last?.content ?? ""
        #expect(retryOutput.contains("Look at Notes first") || retryOutput.contains("has control of an app"))
    }

    @Test func delayedReadAcrossTakeoverIsCancelledAndDiscardedEvenAfterResume() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture()
        let gate = ControlledGate()
        defer { gate.release() }
        let readEntered = LockedFlag()
        fixture.setObserveHook {
            readEntered.set()
            await gate.enterAndWaitForRelease()
        }

        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [.text("Read invalidated by handover.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: FakeDesktop(),
            nativeDesktopObserver: fixture
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.submitDesktopRequest("Inspect Notes", to: id, intendedApp: fixture.windowATarget.app, mode: .guide)
        await eventually { model.pendingApproval(of: id) != nil }
        model.resolveApproval(try #require(model.pendingApproval(of: id)).id, approve: true)
        await eventually { readEntered.value }

        // Second teammate starts AND finishes handover while the first teammate's AX read is suspended.
        let other = model.addAgent()
        let handOverTask = Task { @MainActor in
            await model.handOver(
                "Notes",
                task: "Enter private code",
                generation: model.desktopGenerations[other.id, default: 0],
                mode: nil,
                as: other
            )
        }
        await eventually { model.pendingApproval(of: other.id) != nil }
        model.resolveApproval(try #require(model.pendingApproval(of: other.id)).id, approve: true)
        _ = await handOverTask.value

        gate.release()
        await model.waitForReply(id)

        // Late observation was discarded and never returned as valid AX outline!
        let toolOutput = provider.received.last?.turns.last?.content ?? ""
        #expect(!toolOutput.contains("Meeting Notes"))
        #expect(toolOutput.lowercased().contains("handover") || toolOutput.lowercased().contains("cancelled"))
    }

    @Test func queuedTransientImageStrippedBeforeProviderStreamIfTakeoverOccursBeforeSend() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture()
        fixture.switchToWindowB()
        fixture.setBackend(
            kind: .nativeAX,
            capabilities: [.listApps, .observeAX, .captureWindow],
            supportsCapture: true,
            supportedModes: []
        )
        let screen = FakeScreenCaptureBridge()
        screen.windowBounds = DesktopRect(x: 0, y: 0, width: 600, height: 400)
        let capturer = GuardedDesktopCapturer(bridge: screen)

        // Round 2 executes capture_window AND hand_over in the same turn: capture finishes first,
        // then hand_over triggers takeover before the next provider stream starts!
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#, id: "r1")],
            [
                call("capture_window", #"{"app":"Notes"}"#, id: "c1"),
                call("hand_over", #"{"app":"Notes","task":"Finish secret step"}"#, id: "h1"),
            ],
            [.text("No stale image sent.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: FakeDesktop(),
            nativeDesktopObserver: fixture,
            desktopCapturer: capturer
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.submitDesktopRequest("Capture then hand over", to: id, intendedApp: fixture.windowBTarget.app, mode: .guide)
        // Approve read, capture, transfer, AND handover.
        for _ in 0..<5 {
            await eventually { model.pendingApproval(of: id) != nil || provider.received.count >= 3 }
            guard let card = model.pendingApproval(of: id) else { break }
            model.resolveApproval(card.id, approve: true)
        }
        await model.waitForReply(id)

        // Even though capture completed before hand_over, the takeover bumped takeoverEpoch before
        // the next provider stream, so the queued transient image MUST be stripped!
        let sentImages = provider.received.flatMap(\.turns).flatMap(\.images).count
        #expect(sentImages == 0)
    }

    @Test(arguments: ["button “Enviar”", "checkbox “Pinned”"])
    func explicitBackgroundCLIOnlyRejectsUntypedOrUnverifiedActionsWithZeroDispatch(_ cliControl: String) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let cli = ScriptedCLIOnlyReader(controlDescription: cliControl)
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("click_in_app", #"{"app":"Notes","ref":"e2"}"#)],
            [.text("Refused safely.")],
        ])
        // Native observer defaults to UnavailableDesktopObserver; ONLY CLI is ready.
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: cli
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.submitDesktopRequest("Help", to: id, intendedApp: nil, mode: .background)
        for _ in 0..<3 {
            await eventually { model.pendingApproval(of: id) != nil || provider.received.count >= 3 }
            guard let card = model.pendingApproval(of: id) else { break }
            model.resolveApproval(card.id, approve: true)
        }
        await model.waitForReply(id)

        // Explicit Background must NEVER fall through to unguarded legacy desktop.act!
        #expect(cli.sink.actions.isEmpty)
    }

    @Test func nativeBecomingUnavailableMidAnswerNeverDowngradesToCLIOrReplaysAcrossBackends() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture()
        let cli = ScriptedCLIOnlyReader(controlDescription: "checkbox “Pinned”")
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("click_in_app", #"{"app":"Notes","ref":"e4"}"#)],
            [call("look_at_app", #"{"app":"Notes"}"#, id: "read-after-loss")],
            [.text("Stopped without downgrading.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: cli,
            nativeDesktopObserver: fixture
        ).offeringEveryTool()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.submitDesktopRequest("Pin note", to: id, intendedApp: fixture.windowATarget.app, mode: .background)
        await eventually { model.pendingApproval(of: id) != nil }
        let readCard = try #require(model.pendingApproval(of: id))
        model.resolveApproval(readCard.id, approve: true)

        // Wait for the click approval card, then revoke native AX availability mid-answer while CLI is installed!
        await eventually {
            guard let next = model.pendingApproval(of: id) else { return false }
            return next.id != readCard.id
        }
        let opCard = try #require(model.pendingApproval(of: id))
        fixture.setBackend(
            kind: .nativeAX,
            capabilities: [],
            availability: .missingAccessibilityPermission(message: "Accessibility permission revoked."),
            supportsCapture: false,
            supportedModes: []
        )
        model.resolveApproval(opCard.id, approve: true)
        await model.waitForReply(id)

        // Zero CLI fallback calls, zero native dispatches, zero cross-backend replay!
        #expect(cli.sink.actions.isEmpty)
        #expect(cli.lookCount == 0)
        #expect(fixture.dispatched.isEmpty)
    }

    @Test func incompletePostObservationReturnsUnknownWithZeroRetriesForValueDestinationAndReportedVerification() async throws {
        let clock = MutableDesktopClock()
        let fixture = DeterministicDesktopFixture(clock: clock)
        let partial = ToggleableIncompletePostObserver(fixture: fixture)
        let controller = DesktopSessionController(
            observer: partial,
            capturer: UnavailableDesktopCapturer(),
            executor: fixture,
            clock: { clock.now },
            waitUntil: { await clock.waitUntil($0) },
            revalidateTarget: { @Sendable _ in fixture.activeTarget }
        )

        // 1. expectedValue with incomplete post-observation (truncatedByChildLimit = true) -> .unknown, 0 retries!
        partial.incompleteAfterDispatch = true
        fixture.setNextExecution(report: DesktopExecutionReport(dispatched: true, effectVerified: false, detail: "Posted"))
        let s1 = controller.startSession(agentID: UUID(), mode: .background)
        let o1 = try #require(await controller.observe(sessionID: s1.id, app: "Notes", readConsentGranted: true).value)
        let r1 = DesktopOperationRequest(
            sessionID: s1.id,
            target: o1.target,
            generation: o1.generation,
            operation: .setValue(ref: "e1", text: "June"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Rename title", expectedValue: "June")
        )
        let out1 = await controller.perform(r1) { .matching($0, agentID: s1.agentID, approvedAt: clock.now) }
        #expect(fixture.dispatched.count == 1)
        guard case let .unknown(reason1, mayHave1) = out1 else {
            Issue.record("Expected .unknown for incomplete post-observation on expectedValue, got \(out1)")
            return
        }
        #expect(mayHave1)
        #expect(reason1.contains("incomplete"))

        // 2. destination with incomplete post-observation -> .unknown, 0 retries!
        let s2 = controller.startSession(agentID: UUID(), mode: .background)
        let o2 = try #require(await controller.observe(sessionID: s2.id, app: "Notes", readConsentGranted: true).value)
        let r2 = DesktopOperationRequest(
            sessionID: s2.id,
            target: o2.target,
            generation: o2.generation,
            operation: .press(ref: "e4"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Pin", destination: "Meeting Notes")
        )
        let out2 = await controller.perform(r2) { .matching($0, agentID: s2.agentID, approvedAt: clock.now) }
        #expect(fixture.dispatched.count == 2)
        guard case let .unknown(_, mayHave2) = out2, mayHave2 else {
            Issue.record("Expected .unknown for incomplete post-observation on destination, got \(out2)")
            return
        }

        // 3. report.effectVerified == true with incomplete post-observation -> .unknown, 0 retries!
        fixture.setNextExecution(report: DesktopExecutionReport(dispatched: true, effectVerified: true, detail: "Reported"))
        let s3 = controller.startSession(agentID: UUID(), mode: .background)
        let o3 = try #require(await controller.observe(sessionID: s3.id, app: "Notes", readConsentGranted: true).value)
        let r3 = DesktopOperationRequest(
            sessionID: s3.id,
            target: o3.target,
            generation: o3.generation,
            operation: .press(ref: "e4"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Pin")
        )
        let out3 = await controller.perform(r3) { .matching($0, agentID: s3.agentID, approvedAt: clock.now) }
        #expect(fixture.dispatched.count == 3)
        guard case let .unknown(_, mayHave3) = out3, mayHave3 else {
            Issue.record("Expected .unknown for incomplete post-observation even when report.effectVerified is true, got \(out3)")
            return
        }

        // 4. Positive complete-coverage controls: ALL THREE verify cleanly when post-observation is complete!
        partial.incompleteAfterDispatch = false
        fixture.setNextExecution(report: DesktopExecutionReport(dispatched: true, effectVerified: false, detail: "Posted"))
        let s4 = controller.startSession(agentID: UUID(), mode: .background)
        let o4 = try #require(await controller.observe(sessionID: s4.id, app: "Notes", readConsentGranted: true).value)
        let r4 = DesktopOperationRequest(
            sessionID: s4.id,
            target: o4.target,
            generation: o4.generation,
            operation: .setValue(ref: "e1", text: "July"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Rename title", expectedValue: "July")
        )
        guard case .verified = await controller.perform(r4, approve: { .matching($0, agentID: s4.agentID, approvedAt: clock.now) }) else {
            Issue.record("Complete post-observation must verify matching expectedValue")
            return
        }

        let s5 = controller.startSession(agentID: UUID(), mode: .background)
        let o5 = try #require(await controller.observe(sessionID: s5.id, app: "Notes", readConsentGranted: true).value)
        let r5 = DesktopOperationRequest(
            sessionID: s5.id,
            target: o5.target,
            generation: o5.generation,
            operation: .press(ref: "e4"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Pin", destination: "Meeting Notes")
        )
        guard case .verified = await controller.perform(r5, approve: { .matching($0, agentID: s5.agentID, approvedAt: clock.now) }) else {
            Issue.record("Complete post-observation must verify matching destination")
            return
        }

        fixture.setNextExecution(report: DesktopExecutionReport(dispatched: true, effectVerified: true, detail: "Reported"))
        let s6 = controller.startSession(agentID: UUID(), mode: .background)
        let o6 = try #require(await controller.observe(sessionID: s6.id, app: "Notes", readConsentGranted: true).value)
        let r6 = DesktopOperationRequest(
            sessionID: s6.id,
            target: o6.target,
            generation: o6.generation,
            operation: .press(ref: "e4"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Pin")
        )
        guard case .verified = await controller.perform(r6, approve: { .matching($0, agentID: s6.agentID, approvedAt: clock.now) }) else {
            Issue.record("Complete post-observation must verify reported verification")
            return
        }
    }
}

private final class ScriptedCLIOnlyReader: DesktopReader, @unchecked Sendable {
    let sink = FakeDesktop()
    let controlDescription: String
    private let lock = NSLock()
    private var _lookCount = 0
    var lookCount: Int { lock.withLock { _lookCount } }
    init(controlDescription: String) { self.controlDescription = controlDescription }
    func toolURL() -> URL? { sink.toolURL() }
    func isTrusted() -> Bool { true }
    func openApps() async throws -> [String] { ["Notes"] }
    func look(at app: String) async throws -> DesktopWindow {
        lock.withLock { _lookCount += 1 }
        return DesktopWindow(
            app: app,
            snapshotID: "cli1",
            outline: "\(controlDescription) [e2]",
            controls: ["e2": controlDescription]
        )
    }
    func act(_ action: DesktopAction) async throws -> String { try await sink.act(action) }
}

private final class ToggleableIncompletePostObserver: DesktopObserver, @unchecked Sendable {
    let fixture: DeterministicDesktopFixture
    private let lock = NSLock()
    private var _incompleteAfterDispatch = false
    var incompleteAfterDispatch: Bool {
        get { lock.withLock { _incompleteAfterDispatch } }
        set { lock.withLock { _incompleteAfterDispatch = newValue } }
    }
    init(fixture: DeterministicDesktopFixture) { self.fixture = fixture }
    var backendKind: DesktopBackendKind { .nativeAX }
    var capabilities: DesktopCapabilities { fixture.capabilities }
    func availability() -> DesktopAvailability { fixture.availability() }
    func openApps() async throws -> [DesktopAppInstance] { try await fixture.openApps() }
    func resolveTarget(app: String, preferredTarget: DesktopTarget?) async throws -> DesktopTarget? {
        try await fixture.resolveTarget(app: app, preferredTarget: preferredTarget)
    }
    func observe(app: String, preferredTarget: DesktopTarget?) async throws -> DesktopObservation {
        var obs = try await fixture.observe(app: app, preferredTarget: preferredTarget)
        if incompleteAfterDispatch, !fixture.dispatched.isEmpty {
            obs.coverage.truncatedByChildLimit = true
        }
        return obs
    }
}

private final class GatedTestCapturer: DesktopCapturer, @unchecked Sendable {
    let gate: ControlledGate
    private let lock = NSLock()
    private var _calls = 0
    var supportsCapture: Bool { true }
    var callCount: Int { lock.withLock { _calls } }
    init(gate: ControlledGate) { self.gate = gate }
    func capture(_ request: DesktopCaptureRequest) async throws -> DesktopCaptureResult {
        lock.withLock { _calls += 1 }
        await gate.enterAndWaitForRelease()
        return DesktopCaptureResult(
            target: request.scope.target,
            mediaType: "image/png",
            bytes: Data([0x89, 0x50, 0x4E, 0x47]),
            width: 320,
            height: 200,
            capturedAt: .now,
            frameHash: "gated-\(callCount)"
        )
    }
}

private final class AmbiguousOrMissingPostActionObserver: DesktopObserver, DesktopExecutor, @unchecked Sendable {
    enum Mode { case ambiguous, missing, verifiedToggle }
    private let lock = NSLock()
    private let clock: MutableDesktopClock
    private var seq = 0
    private var _mode: Mode = .ambiguous
    var mode: Mode {
        get { lock.withLock { _mode } }
        set { lock.withLock { _mode = newValue; seq = 0 } }
    }
    let target = DesktopTarget(
        app: DesktopAppInstance(appName: "Notes", bundleID: "com.example.Notes", processID: 4100),
        window: DesktopWindowID(windowID: "win-a", title: "Meeting Notes", documentIdentity: "doc-april")
    )
    init(clock: MutableDesktopClock) { self.clock = clock }
    var backendKind: DesktopBackendKind { .nativeAX }
    var capabilities: DesktopCapabilities { [.listApps, .observeAX, .actAX] }
    var supportedModes: Set<DesktopMode> { [.background] }
    func availability() -> DesktopAvailability { .ready(backend: .nativeAX, capabilities: capabilities) }
    func openApps() async throws -> [DesktopAppInstance] { [target.app] }
    func resolveTarget(app: String, preferredTarget: DesktopTarget?) async throws -> DesktopTarget? { target }
    func observe(app: String, preferredTarget: DesktopTarget?) async throws -> DesktopObservation {
        let (s, m) = lock.withLock { () -> (Int, Mode) in
            seq += 1
            return (seq, _mode)
        }
        let gen = DesktopSnapshotGeneration(backend: .nativeAX, snapshotID: "post-\(s)", sequence: s, capturedAt: clock.now)
        let baseControl = DesktopControl(
            ref: "e1",
            backendRef: "ax:e1",
            role: "checkbox",
            label: "Pinned",
            value: "0",
            bounds: DesktopRect(x: 100, y: 200, width: 100, height: 24),
            supportedOperations: [.press]
        )
        var controls: [String: DesktopControl] = [:]
        if s == 1 {
            controls["e1"] = baseControl
        } else {
            switch m {
            case .ambiguous:
                controls["e1"] = baseControl
                controls["e2"] = DesktopControl(
                    ref: "e2",
                    backendRef: "ax:e2",
                    role: "checkbox",
                    label: "Pinned",
                    value: "1",
                    bounds: DesktopRect(x: 108, y: 204, width: 100, height: 24),
                    supportedOperations: [.press]
                )
            case .missing:
                controls = [:]
            case .verifiedToggle:
                var toggled = baseControl
                toggled.value = "1"
                controls["e1"] = toggled
            }
        }
        return DesktopObservation(
            target: target,
            targetIdentityVerified: true,
            generation: gen,
            outline: "window “Meeting Notes”",
            controls: controls,
            windowBounds: DesktopRect(x: 0, y: 0, width: 600, height: 400)
        )
    }
    func execute(_ request: DesktopOperationRequest, control: DesktopControl?, mode: DesktopMode) async throws -> DesktopExecutionReport {
        DesktopExecutionReport(dispatched: true, effectVerified: false, detail: "Dispatched AXPress.")
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    var value: Bool { lock.withLock { _value } }
    func set() { lock.withLock { _value = true } }
}

/// Simulates a window where an unrelated status clock ticks between observations while the
/// targeted button remains completely unchanged.
private final class UnrelatedDriftObserver: DesktopObserver, DesktopExecutor, @unchecked Sendable {
    private let lock = NSLock()
    private let clock: MutableDesktopClock
    private var seq = 0
    let target = DesktopTarget(
        app: DesktopAppInstance(appName: "Notes", bundleID: "com.example.Notes", processID: 4100),
        window: DesktopWindowID(windowID: "win-a", title: "Meeting Notes", documentIdentity: "doc-april")
    )
    init(clock: MutableDesktopClock) { self.clock = clock }
    var backendKind: DesktopBackendKind { .nativeAX }
    var capabilities: DesktopCapabilities { [.listApps, .observeAX, .actAX] }
    var supportedModes: Set<DesktopMode> { [.background] }
    func availability() -> DesktopAvailability { .ready(backend: .nativeAX, capabilities: capabilities) }
    func openApps() async throws -> [DesktopAppInstance] { [target.app] }
    func resolveTarget(app: String, preferredTarget: DesktopTarget?) async throws -> DesktopTarget? { target }
    func observe(app: String, preferredTarget: DesktopTarget?) async throws -> DesktopObservation {
        let s = lock.withLock { () -> Int in seq += 1; return seq }
        let gen = DesktopSnapshotGeneration(backend: .nativeAX, snapshotID: "u\(s)", sequence: s, capturedAt: clock.now)
        let save = DesktopControl(
            ref: "e1", backendRef: "nativeax:e1", role: "button", label: "Save",
            supportedOperations: [.press], axIdentifier: "btn-save", structuralPath: [0]
        )
        // Unrelated clock text changes on every observation, while Save button stays identical!
        return DesktopObservation(
            target: target,
            generation: gen,
            outline: "window “Meeting Notes”\n  text “Clock 12:0\(s)”\n  button “Save” [e1]",
            controls: ["e1": save]
        )
    }
    func execute(_ request: DesktopOperationRequest, control: DesktopControl?, mode: DesktopMode) async throws -> DesktopExecutionReport {
        DesktopExecutionReport(dispatched: true, effectVerified: false, detail: "Dispatched AXPress.")
    }
}

/// Returns look_at_app, then capture_window, then fails with a rate-limit error to trigger backup failover.
private final class FailOnThirdStreamProvider: ChatProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var step = 0

    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        let current = lock.withLock { () -> Int in
            defer { step += 1 }
            return step
        }
        return AsyncThrowingStream { continuation in
            if current == 0 {
                continuation.yield(call("look_at_app", #"{"app":"Notes"}"#))
                continuation.finish()
            } else if current == 1 {
                continuation.yield(call("capture_window", #"{"app":"Notes"}"#))
                continuation.finish()
            } else {
                continuation.finish(throwing: ProviderError.http(status: 429, body: "rate limited"))
            }
        }
    }
}

// MARK: Local test helpers

/// Scripted provider that fires a deterministic hook right before yielding each step's events.
private final class HookedScriptedProvider: ChatProvider, @unchecked Sendable {
    private let lock = NSLock()
    private let steps: [[StreamEvent]]
    private let beforeStep: @Sendable (Int) -> Void
    private var nextIndex = 0
    private var _received: [(model: String, turns: [ChatTurn], tools: [ToolSpec])] = []

    var received: [(model: String, turns: [ChatTurn], tools: [ToolSpec])] { lock.withLock { _received } }

    init(steps: [[StreamEvent]], beforeStep: @escaping @Sendable (Int) -> Void) {
        self.steps = steps
        self.beforeStep = beforeStep
    }

    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        let (index, events) = lock.withLock { () -> (Int, [StreamEvent]) in
            _received.append((model, turns, tools))
            let i = nextIndex
            nextIndex += 1
            return (i, i < steps.count ? steps[i] : [])
        }
        beforeStep(index)
        return AsyncThrowingStream { continuation in
            for event in events { continuation.yield(event) }
            continuation.finish()
        }
    }
}

/// Holds a stream open until `release()` is called, so tests can verify emergency stop leaves unrelated chats alive.
private final class SlowStreamProvider: ChatProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<StreamEvent, Error>.Continuation?
    private var released = false

    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { cont in
            let alreadyReleased = lock.withLock { () -> Bool in
                if released { return true }
                continuation = cont
                return false
            }
            if alreadyReleased {
                cont.yield(.text("Summary complete."))
                cont.finish()
            }
        }
    }

    func release() {
        let cont = lock.withLock { () -> AsyncThrowingStream<StreamEvent, Error>.Continuation? in
            released = true
            let c = continuation
            continuation = nil
            return c
        }
        cont?.yield(.text("Summary complete."))
        cont?.finish()
    }
}

/// Mimics real `SpeechListener`: `finish()` returns partial transcript, `stop()` cancels and returns nil.
private final class PartialFinalizeTestListener: CallListening, @unchecked Sendable {
    private let lock = NSLock()
    private let partialText: String
    private var continuation: CheckedContinuation<String?, Error>?
    private var _didFinish = false
    private var _didCancel = false

    init(partialText: String) { self.partialText = partialText }

    var didFinish: Bool { lock.withLock { _didFinish } }
    var didCancel: Bool { lock.withLock { _didCancel } }

    func listen(level: @escaping @Sendable (Double) -> Void) async throws -> String? {
        try await withCheckedThrowingContinuation { cont in
            let immediate: String?? = lock.withLock {
                if _didCancel { return .some(nil) }
                if _didFinish { return .some(partialText) }
                continuation = cont
                return nil
            }
            if let immediate { cont.resume(returning: immediate) }
        }
    }

    func finish() {
        let cont = lock.withLock { () -> CheckedContinuation<String?, Error>? in
            _didFinish = true
            let c = continuation
            continuation = nil
            return c
        }
        cont?.resume(returning: partialText)
    }

    func stop() {
        let cont = lock.withLock { () -> CheckedContinuation<String?, Error>? in
            _didCancel = true
            let c = continuation
            continuation = nil
            return c
        }
        cont?.resume(returning: nil)
    }
}

/// Tests stable control relocation across ref reordering and no-op AX return codes.
private final class ReorderingControlObserver: DesktopObserver, DesktopExecutor, @unchecked Sendable {
    enum Mode { case reorderedWrongValue, noOpPress, reorderedCorrectValue }
    private let lock = NSLock()
    private let clock: MutableDesktopClock
    private var seq = 0
    private var hasDispatched = false
    var mode: Mode = .reorderedWrongValue

    let target = DesktopTarget(
        app: DesktopAppInstance(appName: "Notes", bundleID: "com.example.Notes", processID: 4100),
        window: DesktopWindowID(windowID: "win-a", title: "Meeting Notes", documentIdentity: "doc-april")
    )

    init(clock: MutableDesktopClock) { self.clock = clock }

    var backendKind: DesktopBackendKind { .nativeAX }
    var capabilities: DesktopCapabilities { [.listApps, .observeAX, .actAX] }
    var supportedModes: Set<DesktopMode> { [.background] }
    func availability() -> DesktopAvailability { .ready(backend: .nativeAX, capabilities: capabilities) }
    func openApps() async throws -> [DesktopAppInstance] { [target.app] }
    func resolveTarget(app: String, preferredTarget: DesktopTarget?) async throws -> DesktopTarget? { target }

    func observe(app: String, preferredTarget: DesktopTarget?) async throws -> DesktopObservation {
        let (nextSeq, dispatched, currentMode) = lock.withLock { () -> (Int, Bool, Mode) in
            seq += 1
            let d = hasDispatched
            hasDispatched = false
            return (seq, d, mode)
        }
        let gen = DesktopSnapshotGeneration(backend: .nativeAX, snapshotID: "s\(nextSeq)", sequence: nextSeq, capturedAt: clock.now)

        if !dispatched || currentMode == .noOpPress {
            let title = DesktopControl(
                ref: "e1", backendRef: "nativeax:e1", role: "textfield", label: "Title", value: "April",
                supportedOperations: [.focus, .setValue], axIdentifier: "field-title", structuralPath: [0, 0]
            )
            let save = DesktopControl(
                ref: "e2", backendRef: "nativeax:e2", role: "button", label: "Save",
                supportedOperations: [.press], axIdentifier: "btn-save", structuralPath: [0, 1]
            )
            return DesktopObservation(target: target, generation: gen, outline: "Title=April\nSave", controls: ["e1": title, "e2": save])
        }

        // Post-action observation with REORDERED short refs (e1 and e2 swapped!).
        let otherField = DesktopControl(
            ref: "e1", backendRef: "nativeax:e1", role: "textfield", label: "Other", value: "June",
            supportedOperations: [.focus, .setValue], axIdentifier: "field-other", structuralPath: [0, 2]
        )
        let titleValue = currentMode == .reorderedCorrectValue ? "June" : "April"
        let titleMoved = DesktopControl(
            ref: "e2", backendRef: "nativeax:e2", role: "textfield", label: "Title", value: titleValue,
            supportedOperations: [.focus, .setValue], axIdentifier: "field-title", structuralPath: [0, 0]
        )
        return DesktopObservation(
            target: target, generation: gen, outline: "Other=June\nTitle=\(titleValue)",
            controls: ["e1": otherField, "e2": titleMoved]
        )
    }

    func execute(_ request: DesktopOperationRequest, control: DesktopControl?, mode: DesktopMode) async throws -> DesktopExecutionReport {
        lock.withLock { hasDispatched = true }
        // Mimics real SystemAXActionBridge: NEVER claims effectVerified=true from AXError.success alone.
        return DesktopExecutionReport(dispatched: true, effectVerified: false, detail: "Dispatched AX action.")
    }
}
