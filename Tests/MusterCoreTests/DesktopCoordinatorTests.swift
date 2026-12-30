import Foundation
import MusterCore
import Testing

/// Independent-app offline fixture supporting two distinct apps (`Notes` and `TextEdit`) concurrently.
final class MultiAppDesktopFixture: DesktopObserver, DesktopExecutor, @unchecked Sendable {
    private let lock = NSLock()
    private let clock: MutableDesktopClock
    private var sequence = 0
    private var notesTitle = "April"
    private var textEditBody = "Draft"
    private var _dispatched: [(app: String, op: DesktopOperationKind)] = []
    private var _executeGateByApp: [String: ControlledGate] = [:]

    init(clock: MutableDesktopClock) {
        self.clock = clock
    }

    var backendKind: DesktopBackendKind { .nativeAX }
    var capabilities: DesktopCapabilities { [.listApps, .observeAX, .actAX] }
    var supportedModes: Set<DesktopMode> { [.background] }
    var dispatched: [(app: String, op: DesktopOperationKind)] { lock.withLock { _dispatched } }

    func setGate(_ gate: ControlledGate?, forApp app: String) {
        lock.withLock { _executeGateByApp[app.lowercased()] = gate }
    }

    var notesTarget: DesktopTarget {
        DesktopTarget(
            app: DesktopAppInstance(appName: "Notes", bundleID: "com.apple.Notes", processID: 1200),
            window: DesktopWindowID(windowID: "win-notes", title: "Meeting Notes", documentIdentity: "doc-april")
        )
    }

    var textEditTarget: DesktopTarget {
        DesktopTarget(
            app: DesktopAppInstance(appName: "TextEdit", bundleID: "com.apple.TextEdit", processID: 1300),
            window: DesktopWindowID(windowID: "win-textedit", title: "Letter", documentIdentity: "doc-letter")
        )
    }

    func availability() -> DesktopAvailability { .ready(backend: .nativeAX, capabilities: capabilities) }
    func openApps() async throws -> [DesktopAppInstance] { [notesTarget.app, textEditTarget.app] }

    func observe(app: String, preferredTarget: DesktopTarget?) async throws -> DesktopObservation {
        lock.withLock {
            sequence += 1
            let snapID = "m-\(sequence)"
            let isNotes = app.lowercased() == "notes"
            let target = isNotes ? notesTarget : textEditTarget
            let value = isNotes ? notesTitle : textEditBody
            let control = DesktopControl(
                ref: "e1",
                backendRef: "nativeax:\(target.app.processID):\(target.window.windowID):\(snapID):e1",
                role: "textfield",
                label: isNotes ? "Title" : "Body",
                value: value,
                bounds: DesktopRect(x: 100, y: 100, width: 240, height: 30),
                supportedOperations: [.focus, .setValue],
                sensitivity: .normal
            )
            return DesktopObservation(
                target: target,
                targetIdentityVerified: true,
                generation: DesktopSnapshotGeneration(backend: .nativeAX, snapshotID: snapID, sequence: sequence, capturedAt: clock.now),
                outline: "window “\(target.window.title)”\n  textfield “\(control.label)” = \(value) [e1]",
                controls: ["e1": control]
            )
        }
    }

    func execute(
        _ request: DesktopOperationRequest,
        control: DesktopControl?,
        mode: DesktopMode
    ) async throws -> DesktopExecutionReport {
        let appKey = request.target.app.appName.lowercased()
        let gate = lock.withLock { _executeGateByApp[appKey] }
        if let gate { await gate.enterAndWaitForRelease() }
        lock.withLock {
            _dispatched.append((request.target.app.appName, request.operation))
            if case let .setValue(_, text) = request.operation {
                if appKey == "notes" { notesTitle = text } else { textEditBody = text }
            }
        }
        return DesktopExecutionReport(dispatched: true, effectVerified: true, detail: "Updated.")
    }
}

@MainActor
@Suite("Phase 4: Verified Background coordinator and 5-step demo")
struct DesktopCoordinatorTests {
    let agentA = UUID()
    let agentB = UUID()

    /// Exercises all FIVE demo steps from spec 0004 end-to-end on a disposable document fixture.
    @Test func allFiveDemoStepsPassDeterministically() async throws {
        let clock = MutableDesktopClock()
        let fixture = DeterministicDesktopFixture(clock: clock)
        let controller = DesktopSessionController(
            observer: fixture,
            executor: fixture,
            clock: { clock.now },
            waitUntil: { deadline in await clock.waitUntil(deadline) },
            revalidateTarget: { @Sendable _ in fixture.activeTarget }
        )
        let coordinator = DesktopCoordinator(controller: controller)

        // Step 1: Guide — "Where do I change the title?" -> points to field, zero changes.
        let guideSession = coordinator.startSession(agentID: agentA, mode: .guide)
        let obs1 = try #require(await coordinator.observe(sessionID: guideSession.id, app: "Notes", readConsentGranted: true).value)
        #expect(obs1.control(for: "e1")?.value == "April")
        let guideAttempt = DesktopOperationRequest(
            sessionID: guideSession.id, target: obs1.target, generation: obs1.generation,
            operation: .setValue(ref: "e1", text: "June"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Rename to June", expectedValue: "June")
        )
        guard case .denied = await coordinator.perform(guideAttempt, approve: { _ in nil }) else {
            Issue.record("Demo step 1 (Guide) must never mutate")
            return
        }
        #expect(fixture.dispatched.isEmpty)

        // Step 2: Preview — "Show me how you'd rename it to June." -> shows field & proposed value, zero changes.
        let previewSession = coordinator.changeMode(for: agentA, to: .preview)
        let obs2 = try #require(await coordinator.observe(sessionID: previewSession.id, app: "Notes", readConsentGranted: true).value)
        let previewReq = DesktopOperationRequest(
            sessionID: previewSession.id, target: obs2.target, generation: obs2.generation,
            operation: .setValue(ref: "e1", text: "June"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Rename to June", expectedValue: "June")
        )
        guard case let .previewed(summary, bounds, _) = await coordinator.perform(previewReq, approve: { _ in nil }) else {
            Issue.record("Demo step 2 (Preview) must return .previewed")
            return
        }
        #expect(summary == "Rename to June")
        #expect(bounds != nil)
        #expect(fixture.dispatched.isEmpty)

        // Step 3: Background — explicitly switch, approve edit -> fresh post-observation confirms "June"!
        let bgSession = coordinator.changeMode(for: agentA, to: .background)
        let obs3 = try #require(await coordinator.observe(sessionID: bgSession.id, app: "Notes", readConsentGranted: true).value)
        let editReq = DesktopOperationRequest(
            sessionID: bgSession.id, target: obs3.target, generation: obs3.generation,
            operation: .setValue(ref: "e1", text: "June"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Rename to June", expectedValue: "June")
        )
        let step3Outcome = await coordinator.perform(editReq) { req in
            DesktopApprovalBinding.matching(req, agentID: agentA, approvedAt: clock.now)
        }
        guard case let .verified(_, postObs) = step3Outcome else {
            Issue.record("Demo step 3 (Background) must verify June, got \(step3Outcome)")
            return
        }
        #expect(postObs?.control(for: "e1")?.value == "June")
        #expect(fixture.dispatched.count == 1)

        // Step 4: Switch documents during approval -> second document stays untouched!
        let obs4 = try #require(await coordinator.observe(sessionID: bgSession.id, app: "Notes", readConsentGranted: true).value)
        let gate4 = DelayedApprovalGate()
        let req4 = DesktopOperationRequest(
            sessionID: bgSession.id, target: obs4.target, generation: obs4.generation,
            operation: .setValue(ref: "e1", text: "July"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Rename to July", expectedValue: "July")
        )
        let task4 = Task { @MainActor in
            await coordinator.perform(req4) { req in await gate4.waitForApproval(req) }
        }
        let pending4 = await gate4.waitUntilRequested()
        fixture.switchToWindowB() // Person switches to Budget document during approval!
        gate4.resolve(with: DesktopApprovalBinding.matching(pending4, agentID: agentA, approvedAt: clock.now))
        guard case .stale = await task4.value else {
            Issue.record("Demo step 4 must fail as stale when switching documents during approval")
            return
        }
        #expect(fixture.dispatched.count == 1)

        // Step 5: Double Escape while waiting -> card closes, reservation released, late approval cannot dispatch!
        fixture.switchToWindowA()
        let obs5 = try #require(await coordinator.observe(sessionID: bgSession.id, app: "Notes", readConsentGranted: true).value)
        let gate5 = DelayedApprovalGate()
        let req5 = DesktopOperationRequest(
            sessionID: bgSession.id, target: obs5.target, generation: obs5.generation,
            operation: .press(ref: "e2"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Save")
        )
        let task5 = Task { @MainActor in
            await coordinator.perform(req5) { req in await gate5.waitForApproval(req) }
        }
        let pending5 = await gate5.waitUntilRequested()
        var detector = DoubleEscapeDetector()
        _ = detector.recordKeyDown(keyCode: DoubleEscapeDetector.escapeKeyCode, isRepeat: false, at: clock.now)
        let stopped = detector.recordKeyDown(keyCode: DoubleEscapeDetector.escapeKeyCode, isRepeat: false, at: clock.now.addingTimeInterval(0.3))
        #expect(stopped)
        coordinator.emergencyStop(reason: "Emergency stop (Esc ×2)")
        gate5.resolve(with: DesktopApprovalBinding.matching(pending5, agentID: agentA, approvedAt: clock.now))
        guard case .cancelled(_, let mayHaveCompleted) = await task5.value, !mayHaveCompleted else {
            Issue.record("Demo step 5 must return cancelled(mayHaveCompleted: false) on Esc ×2")
            return
        }
        #expect(coordinator.reservations.isEmpty)
        #expect(fixture.dispatched.count == 1)
    }

    @Test func twoTeammatesSerializeOnSameWindowAndRunConcurrentlyOnIndependentApps() async throws {
        // 1. Same window -> serialized! Teammate B waits until Teammate A finishes and releases lock.
        let clock = MutableDesktopClock()
        let sameFixture = DeterministicDesktopFixture(clock: clock)
        let execGate = ControlledGate()
        sameFixture.setExecuteHook { await execGate.enterAndWaitForRelease() }

        let sameController = DesktopSessionController(
            observer: sameFixture,
            executor: sameFixture,
            clock: { clock.now },
            waitUntil: { deadline in await clock.waitUntil(deadline) },
            revalidateTarget: { @Sendable _ in sameFixture.activeTarget }
        )
        let sameCoordinator = DesktopCoordinator(controller: sameController)
        let sessA = sameCoordinator.startSession(agentID: agentA, mode: .background)
        let sessB = sameCoordinator.startSession(agentID: agentB, mode: .background)
        let obsA = try #require(await sameCoordinator.observe(sessionID: sessA.id, app: "Notes", readConsentGranted: true).value)
        let obsB = try #require(await sameCoordinator.observe(sessionID: sessB.id, app: "Notes", readConsentGranted: true).value)

        let reqA = DesktopOperationRequest(
            sessionID: sessA.id, target: obsA.target, generation: obsA.generation,
            operation: .press(ref: "e2"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Save A")
        )
        let reqB = DesktopOperationRequest(
            sessionID: sessB.id, target: obsB.target, generation: obsB.generation,
            operation: .press(ref: "e2"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Save B")
        )

        let taskA = Task { @MainActor in
            await sameCoordinator.perform(reqA) { r in DesktopApprovalBinding.matching(r, agentID: agentA, approvedAt: clock.now) }
        }
        await execGate.waitUntilEntered()
        // While A holds the window reservation in execute, start B; B must NOT dispatch concurrently!
        let taskB = Task { @MainActor in
            await sameCoordinator.perform(reqB) { r in DesktopApprovalBinding.matching(r, agentID: agentB, approvedAt: clock.now) }
        }
        await Task.yield()
        #expect(sameFixture.dispatched.count == 1)

        // Release A -> B proceeds cleanly after A releases reservation.
        sameFixture.setExecuteHook(nil)
        execGate.release()
        _ = await taskA.value
        _ = await taskB.value
        #expect(sameFixture.dispatched.count == 2)
        #expect(sameCoordinator.reservations.isEmpty)

        // 2. Independent apps (Notes vs TextEdit) proceed concurrently when isolated!
        let multi = MultiAppDesktopFixture(clock: clock)
        let notesGate = ControlledGate()
        multi.setGate(notesGate, forApp: "Notes")
        let multiController = DesktopSessionController(
            observer: multi,
            executor: multi,
            clock: { clock.now },
            waitUntil: { deadline in await clock.waitUntil(deadline) },
            revalidateTarget: { @Sendable target in target }
        )
        let multiCoordinator = DesktopCoordinator(controller: multiController)
        let notesSession = multiCoordinator.startSession(agentID: agentA, mode: .background)
        let textSession = multiCoordinator.startSession(agentID: agentB, mode: .background)
        let notesObs = try #require(await multiCoordinator.observe(sessionID: notesSession.id, app: "Notes", readConsentGranted: true).value)
        let textObs = try #require(await multiCoordinator.observe(sessionID: textSession.id, app: "TextEdit", readConsentGranted: true).value)

        let notesTask = Task { @MainActor in
            await multiCoordinator.perform(DesktopOperationRequest(
                sessionID: notesSession.id, target: notesObs.target, generation: notesObs.generation,
                operation: .setValue(ref: "e1", text: "June"),
                expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Update Notes", expectedValue: "June")
            )) { r in DesktopApprovalBinding.matching(r, agentID: agentA, approvedAt: clock.now) }
        }
        await notesGate.waitUntilEntered()

        // While Notes is suspended in execute, TextEdit completes without being blocked!
        let textOutcome = await multiCoordinator.perform(DesktopOperationRequest(
            sessionID: textSession.id, target: textObs.target, generation: textObs.generation,
            operation: .setValue(ref: "e1", text: "Final"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Update TextEdit", expectedValue: "Final")
        )) { r in DesktopApprovalBinding.matching(r, agentID: agentB, approvedAt: clock.now) }
        guard case .verified = textOutcome else {
            Issue.record("Independent app TextEdit must not be blocked by Notes, got \(textOutcome)")
            return
        }
        notesGate.release()
        guard case .verified = await notesTask.value else {
            Issue.record("Notes task should verify after release")
            return
        }
    }

    @Test func loopDetectionHandoffIsolationAndRejectingShortcutsInNativeAXBackground() async throws {
        let clock = MutableDesktopClock()
        let fixture = DeterministicDesktopFixture(clock: clock)
        let controller = DesktopSessionController(
            observer: fixture,
            executor: fixture,
            clock: { clock.now },
            waitUntil: { deadline in await clock.waitUntil(deadline) },
            revalidateTarget: { @Sendable _ in fixture.activeTarget }
        )
        let coordinator = DesktopCoordinator(controller: controller, maxRepeatedOperations: 3)
        let session = coordinator.startSession(agentID: agentA, mode: .background)

        // Repeat the same press twice (allowed), third identical repetition is stopped by loop detector.
        for _ in 0..<2 {
            let obs = try #require(await coordinator.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)
            let req = DesktopOperationRequest(
                sessionID: session.id, target: obs.target, generation: obs.generation,
                operation: .press(ref: "e2"),
                expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Save")
            )
            guard case .verified = await coordinator.perform(req, approve: { r in
                DesktopApprovalBinding.matching(r, agentID: agentA, approvedAt: clock.now)
            }) else {
                Issue.record("Expected first two presses to succeed")
                return
            }
        }
        let obs3 = try #require(await coordinator.observe(sessionID: session.id, app: "Notes", readConsentGranted: true).value)
        let loopReq = DesktopOperationRequest(
            sessionID: session.id, target: obs3.target, generation: obs3.generation,
            operation: .press(ref: "e2"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Save loop")
        )
        guard case .denied(let reason) = await coordinator.perform(loopReq, approve: { r in
            DesktopApprovalBinding.matching(r, agentID: agentA, approvedAt: clock.now)
        }) else {
            Issue.record("Expected 3rd identical operation to be blocked by loop detection")
            return
        }
        #expect(reason.contains("Loop detected"))
        #expect(fixture.dispatched.count == 2)

        // Handoff starts with zero inherited grants or observations.
        let handoff = coordinator.startHandoffSession(for: agentB, mode: .background)
        #expect(handoff.boundTarget == nil)
        #expect(handoff.latestObservation == nil)

        // NativeAXBackgroundExecutor explicitly rejects shortcuts (physical input / focus changes).
        let nativeExec = NativeAXBackgroundExecutor()
        let shortcutReq = DesktopOperationRequest(
            sessionID: session.id, target: obs3.target, generation: obs3.generation,
            operation: .shortcut(keys: "cmd+s"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Save shortcut")
        )
        await #expect(throws: DesktopError.self) {
            _ = try await nativeExec.execute(shortcutReq, control: nil, mode: .background)
        }
    }

    @Test func existingApprovalCardResolvesExactlyOnceAcrossChatAndIsland() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = StateStore(fileURL: dir.appendingPathComponent("state.json"))
        let fixture = DeterministicDesktopFixture()
        let missingCLI = FakeDesktop()
        missingCLI.installed = false
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("click_in_app", #"{"app":"Notes","ref":"e4"}"#)],
            [.text("Pinned once.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: missingCLI,
            nativeDesktopObserver: fixture
        ).offeringEveryTool()
        model.setComputerUse(true)
        let agent = try #require(model.agents.first)
        model.setDesktopMode(.background, for: agent.id)
        model.send("Pin the note", to: agent.id)

        await eventually { model.isWaitingForApproval(agent.id) }
        let look = try #require(model.pendingApproval(of: agent.id))
        model.resolveApproval(look.id, approve: true)

        await eventually { model.pendingApproval(of: agent.id)?.activity.kind == .operate }
        let clickCard = try #require(model.pendingApproval(of: agent.id))

        // Resolve from Island AND simultaneously from Chat -> must execute EXACTLY ONCE!
        model.resolveApproval(clickCard.id, approve: true)
        model.resolveApproval(clickCard.id, approve: true)
        await model.waitForReply(agent.id)

        #expect(fixture.dispatched.count == 1)
        #expect(fixture.dispatched[0].request.operation == .press(ref: "e4"))
        #expect(missingCLI.actions.isEmpty)
    }
}
