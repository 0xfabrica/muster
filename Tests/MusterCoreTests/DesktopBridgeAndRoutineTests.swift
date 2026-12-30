import Foundation
@testable import MusterCore
import Testing

@MainActor
@Suite("Phase 7: Optional MCP bridge and routines policy parity")
struct DesktopBridgeAndRoutineTests {
    let agentA = UUID()
    let agentB = UUID()

    private func makeRouter() -> (
        clock: MutableDesktopClock,
        fixture: DeterministicDesktopFixture,
        coordinator: DesktopCoordinator,
        router: DesktopBridgeAndRoutineRouter
    ) {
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
        let router = DesktopBridgeAndRoutineRouter(
            coordinator: coordinator,
            clock: { clock.now },
            waitUntil: { deadline in await clock.waitUntil(deadline) }
        )
        return (clock, fixture, coordinator, router)
    }

    @Test func directChatBridgeAndRoutineReachIdenticalPolicyDecisions() async throws {
        let (clock, fixture, coordinator, router) = makeRouter()

        // 1. Direct chat in Guide rejects mutation with zero dispatch.
        let chatSession = coordinator.startSession(agentID: agentA, mode: .guide)
        let chatObs = try #require(await coordinator.observe(sessionID: chatSession.id, app: "Notes", readConsentGranted: true).value)
        let chatReq = DesktopOperationRequest(
            sessionID: chatSession.id, target: chatObs.target, generation: chatObs.generation,
            operation: .setValue(ref: "e1", text: "June"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Rename")
        )
        let chatOutcome = await coordinator.perform(chatReq) { r in
            DesktopApprovalBinding.matching(r, agentID: agentA, approvedAt: clock.now)
        }

        // 2. MCP bridge in Guide reaches the exact same .denied decision with zero dispatch.
        let bridgeGrant = try #require(router.openBridgeSession(for: agentA, mode: .guide))
        let bridgeObs = try #require(await router.bridgeObserve(
            sessionID: bridgeGrant.sessionID, callingAgentID: agentA, app: "Notes", readConsentGranted: true
        ).value)
        let bridgeReq = DesktopOperationRequest(
            sessionID: bridgeGrant.sessionID, target: bridgeObs.target, generation: bridgeObs.generation,
            operation: .setValue(ref: "e1", text: "June"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Rename")
        )
        let bridgeOutcome = await router.bridgePerform(bridgeReq, callingAgentID: agentA) { r in
            DesktopApprovalBinding.matching(r, agentID: agentA, approvedAt: clock.now)
        }

        // 3. Routine in Guide (with a present person granting read consent) reaches the exact same .denied decision.
        let routineObs = try #require(await router.routineRequestDesktopHelp(
            agentID: agentA, app: "Notes", requestedMode: .guide, waitTimeout: 10,
            awaitPersonConsent: { true }
        ).value)
        let routineSession = try #require(coordinator.controller.activeSession(for: agentA))
        let routineReq = DesktopOperationRequest(
            sessionID: routineSession.id, target: routineObs.target, generation: routineObs.generation,
            operation: .setValue(ref: "e1", text: "June"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Rename")
        )
        let routineOutcome = await router.routinePerform(routineReq, callingAgentID: agentA) { r in
            DesktopApprovalBinding.matching(r, agentID: agentA, approvedAt: clock.now)
        }

        guard case .denied = chatOutcome, case .denied = bridgeOutcome, case .denied = routineOutcome else {
            Issue.record("Expected identical .denied decisions across directChat, bridge and routine")
            return
        }
        #expect(fixture.dispatched.isEmpty)
    }

    @Test func bridgeRejectsMutatingModesRawCaptureCrossTeammateCallsAndExpiredOrClosedSessions() async throws {
        let (clock, fixture, _, router) = makeRouter()

        // Bridge only allows Guide and Preview (rejects Background and Drive).
        #expect(router.openBridgeSession(for: agentA, mode: .background) == nil)
        #expect(router.openBridgeSession(for: agentA, mode: .drive) == nil)

        let grant = try #require(router.openBridgeSession(for: agentA, mode: .preview, duration: 30))

        // Raw capture primitive is never exposed over bridge.
        guard case .unsupported = router.bridgeAttemptRawCapture(sessionID: grant.sessionID, callingAgentID: agentA) else {
            Issue.record("Bridge must never expose raw capture")
            return
        }

        // Cross-teammate call (agentB using agentA's sessionID) is rejected.
        guard case .blocked(.denied) = await router.bridgeObserve(
            sessionID: grant.sessionID, callingAgentID: agentB, app: "Notes", readConsentGranted: true
        ) else {
            Issue.record("Cross-teammate bridge call must be denied")
            return
        }

        // Preview works for the authorized teammate with zero execution.
        let obs = try #require(await router.bridgeObserve(
            sessionID: grant.sessionID, callingAgentID: agentA, app: "Notes", readConsentGranted: true
        ).value)
        let previewReq = DesktopOperationRequest(
            sessionID: grant.sessionID, target: obs.target, generation: obs.generation,
            operation: .setValue(ref: "e1", text: "June"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Preview rename", expectedValue: "June")
        )
        guard case .previewed = await router.bridgePerform(previewReq, callingAgentID: agentA, approve: { _ in nil }) else {
            Issue.record("Authorized Preview over bridge should return .previewed")
            return
        }

        // Expired bridge session is rejected.
        clock.advance(by: 31)
        guard case .blocked(.cancelled) = await router.bridgeObserve(
            sessionID: grant.sessionID, callingAgentID: agentA, app: "Notes", readConsentGranted: true
        ) else {
            Issue.record("Expired bridge session must be cancelled")
            return
        }

        // Closing a fresh bridge session immediately terminates access.
        let grant2 = try #require(router.openBridgeSession(for: agentA, mode: .guide, duration: 60))
        router.closeBridgeSession(grant2.sessionID)
        guard case .blocked(.cancelled) = await router.bridgeObserve(
            sessionID: grant2.sessionID, callingAgentID: agentA, app: "Notes", readConsentGranted: true
        ) else {
            Issue.record("Closed bridge session must end access")
            return
        }
        #expect(fixture.dispatched.isEmpty)
    }

    @Test func routineWithNoPersonPresentExpiresWithoutTouchingDesktopAndRejectsDriveOrBypass() async throws {
        let (clock, fixture, coordinator, router) = makeRouter()

        // 1. Automatic Drive in a routine is refused immediately.
        guard case .blocked(.unsupported) = await router.routineRequestDesktopHelp(
            agentID: agentA, app: "Notes", requestedMode: .drive, waitTimeout: 10,
            awaitPersonConsent: { true }
        ) else {
            Issue.record("Routine must never enter Drive automatically")
            return
        }

        // 2. With no person present, routine waits and expires without observing or touching the desktop.
        let absentPersonGate = ControlledGate()
        let task = Task { @MainActor in
            await router.routineRequestDesktopHelp(
                agentID: agentA, app: "Notes", requestedMode: .guide, waitTimeout: 10,
                awaitPersonConsent: {
                    await absentPersonGate.enterAndWaitForRelease()
                    return true
                }
            )
        }
        await absentPersonGate.waitUntilEntered()
        clock.advance(by: 11)
        let expiredResult = await task.value
        guard case .blocked(.cancelled) = expiredResult else {
            Issue.record("Routine with no person present must expire cleanly, got \(expiredResult)")
            return
        }
        absentPersonGate.release()
        #expect(fixture.observations.isEmpty)
        #expect(fixture.dispatched.isEmpty)

        // 3. Routine cannot bypass via another teammate or replay a prior approval.
        let obs = try #require(await router.routineRequestDesktopHelp(
            agentID: agentA, app: "Notes", requestedMode: .background, waitTimeout: 10,
            awaitPersonConsent: { true }
        ).value)
        let sessA = try #require(coordinator.controller.activeSession(for: agentA))
        let req = DesktopOperationRequest(
            sessionID: sessA.id, target: obs.target, generation: obs.generation,
            operation: .press(ref: "e2"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Save")
        )
        // Teammate B trying to run using Teammate A's session is blocked.
        guard case .denied = await router.routinePerform(req, callingAgentID: agentB, approve: { r in
            DesktopApprovalBinding.matching(r, agentID: agentA, approvedAt: clock.now)
        }) else {
            Issue.record("Cross-teammate routine bypass must be denied")
            return
        }
        #expect(fixture.dispatched.isEmpty)

        // Single-use approval succeeds once; replay is denied.
        let approvalID = UUID()
        guard case .verified = await router.routinePerform(req, callingAgentID: agentA, approve: { r in
            DesktopApprovalBinding.matching(r, approvalID: approvalID, agentID: agentA, approvedAt: clock.now)
        }) else {
            Issue.record("Valid person-approved routine step should succeed once")
            return
        }
        let obs2 = try #require(await coordinator.observe(sessionID: sessA.id, app: "Notes", readConsentGranted: true).value)
        let req2 = DesktopOperationRequest(
            sessionID: sessA.id, target: obs2.target, generation: obs2.generation,
            operation: .press(ref: "e2"),
            expectedEffect: DesktopExpectedEffect(kind: .localUIEdit, summary: "Save again")
        )
        guard case .denied = await router.routinePerform(req2, callingAgentID: agentA, approve: { r in
            DesktopApprovalBinding.matching(r, approvalID: approvalID, agentID: agentA, approvedAt: clock.now)
        }) else {
            Issue.record("Replayed approval in routine must be denied")
            return
        }
        #expect(fixture.dispatched.count == 1)
    }

    @Test func appModelMCPBridgeExposesOnlyGuideAndPreviewToolsWhileSessionIsOpen() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = StateStore(fileURL: dir.appendingPathComponent("state.json"))
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        let agent = try #require(model.agents.first)

        // When Other apps is off or no desktop session is open -> zero desktop bridge tools exposed.
        #expect(!model.bridgeToolSpecs(for: agent.id).contains { $0.name.hasPrefix("muster_desktop_") })

        // Turning Other apps on + opening Guide session exposes ONLY Guide/Preview bridge tools.
        model.setComputerUse(true)
        model.setDesktopMode(.guide, for: agent.id)
        let names = Set(model.bridgeToolSpecs(for: agent.id).map(\.name))
        #expect(names.contains("muster_desktop_list_apps"))
        #expect(names.contains("muster_desktop_look"))
        #expect(names.contains("muster_desktop_point"))
        #expect(names.contains("muster_desktop_preview"))
        // Never expose raw capture or mutating click/type/press/drive primitives!
        #expect(!names.contains(where: { $0.contains("click") || $0.contains("type") || $0.contains("capture") || $0.contains("drive") }))

        // Closing the desktop session immediately removes bridge desktop tools.
        model.setDesktopMode(nil, for: agent.id)
        #expect(!model.bridgeToolSpecs(for: agent.id).contains { $0.name.hasPrefix("muster_desktop_") })
    }
}
