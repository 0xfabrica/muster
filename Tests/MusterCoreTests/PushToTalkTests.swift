import Foundation
import MusterCore
import Testing

/// Synthetic CallListening fake for deterministic push-to-talk tests (Phase 3).
final class SyntheticPushToTalkListener: CallListening, @unchecked Sendable {
    private let lock = NSLock()
    private var response: Result<String?, any Error>
    private var continuation: CheckedContinuation<String?, any Error>?
    private var _stoppedCount = 0
    private var waitForStop: Bool

    init(transcript: String? = nil, error: (any Error)? = nil, waitForStop: Bool = true) {
        if let error {
            self.response = .failure(error)
        } else {
            self.response = .success(transcript)
        }
        self.waitForStop = waitForStop
    }

    var stoppedCount: Int { lock.withLock { _stoppedCount } }

    func listen(level: @escaping @Sendable (Double) -> Void) async throws -> String? {
        level(0.42)
        if !lock.withLock({ waitForStop }) {
            return try lock.withLock { response }.get()
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                let immediate: Result<String?, any Error>? = lock.withLock {
                    if _stoppedCount > 0 {
                        return response
                    }
                    continuation = cont
                    return nil
                }
                if let immediate { cont.resume(with: immediate) }
            }
        } onCancel: {
            let pending: CheckedContinuation<String?, any Error>? = lock.withLock {
                let c = continuation
                continuation = nil
                return c
            }
            pending?.resume(throwing: CancellationError())
        }
    }

    func stop() {
        let (pending, res) = lock.withLock { () -> (CheckedContinuation<String?, any Error>?, Result<String?, any Error>) in
            _stoppedCount += 1
            let c = continuation
            continuation = nil
            return (c, response)
        }
        pending?.resume(with: res)
    }
}

@MainActor
@Suite("Phase 3: Push-to-talk and voice/text guidance", .serialized)
struct PushToTalkTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    private func notesNativeObserver() -> NativeAXObserver {
        let bridge = FakeAXSystemBridge()
        let notesApp = DesktopAppInstance(appName: "Notes", bundleID: "com.apple.Notes", processID: 1200)
        bridge.windowsByApp["notes"] = RawAXWindowSnapshot(
            app: notesApp,
            window: DesktopWindowID(windowID: "ax:1200:main", title: "Meeting Notes", documentIdentity: "doc-april"),
            root: RawAXNode(
                role: "AXWindow",
                title: "Meeting Notes",
                children: [
                    RawAXNode(
                        role: "AXTextField",
                        title: "Title",
                        value: "April",
                        bounds: DesktopRect(x: 100, y: 80, width: 300, height: 32),
                        isValueSettable: true
                    ),
                ]
            )
        )
        return NativeAXObserver(bridge: bridge)
    }

    @Test func demoStepsOneAndTwoWorkByVoiceAndByTextWithZeroWrites() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = MutableDesktopClock()
        let legacyDesktop = FakeDesktop()
        let provider = ScriptedProvider([
            // Step 1 (voice Guide): "Where do I change the title?"
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("point_at_control", #"{"app":"Notes","ref":"e1","caption":"Change the document title here"}"#)],
            [.text("The Title field is highlighted at the top.")],
            // Step 2 (text Preview): "Show me how you'd rename it to June."
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("preview_action", #"{"app":"Notes","ref":"e1","proposed_value":"June","summary":"Rename title"}"#)],
            [.text("Previewing renaming the Title field to June.")],
        ])

        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            clock: { clock.now },
            desktop: legacyDesktop,
            nativeDesktopObserver: notesNativeObserver()
        ).offeringEveryTool()

        model.setComputerUse(true)
        let agent = try #require(model.agents.first)
        let notesApp = DesktopAppInstance(appName: "Notes", bundleID: "com.apple.Notes", processID: 1200)

        // Step 1 by voice (synthetic transcript): hold -> release once -> Guide overlay!
        let listener = SyntheticPushToTalkListener(transcript: "Where do I change the title?")
        model.makeListener = { listener }
        model.beginPushToTalk(for: agent.id, intendedApp: notesApp, mode: .guide)
        #expect(model.pushToTalkState.isListening)
        #expect(model.activeDesktopApps[agent.id] == "Notes")

        let submission = await model.releasePushToTalk(currentFrontmostApp: { notesApp })
        guard case let .submitted(transcript, targetApp, timing) = submission else {
            Issue.record("Expected submitted voice turn, got \(submission)")
            return
        }
        #expect(transcript == "Where do I change the title?")
        #expect(targetApp == notesApp)
        // Release-to-first-visible-feedback is measured separately from model latency.
        #expect(timing.releaseToFeedbackSeconds == 0)

        // Repeated release must be ignored (no double submit).
        let repeated = await model.releasePushToTalk(currentFrontmostApp: { notesApp })
        #expect(repeated == .duplicateReleaseIgnored)

        await eventually { model.isWaitingForApproval(agent.id) }
        let look1 = try #require(model.pendingApproval(of: agent.id))
        model.resolveApproval(look1.id, approve: true)
        await model.waitForReply(agent.id)

        let guideOverlay = try #require(model.activeDesktopOverlay)
        #expect(guideOverlay.mode == .guide)
        #expect(guideOverlay.controlRef == "e1")
        #expect(legacyDesktop.actions.isEmpty)

        // Step 2 by typed text (Preview):
        model.submitDesktopRequest("Show me how you'd rename it to June.", to: agent.id, intendedApp: notesApp, mode: .preview)
        await eventually { model.isWaitingForApproval(agent.id) }
        let look2 = try #require(model.pendingApproval(of: agent.id))
        model.resolveApproval(look2.id, approve: true)
        await model.waitForReply(agent.id)

        let previewOverlay = try #require(model.activeDesktopOverlay)
        #expect(previewOverlay.mode == .preview)
        #expect(previewOverlay.proposedValue == "June")
        #expect(legacyDesktop.actions.isEmpty)
    }

    @Test func deniedMicrophoneSilenceInterruptedDictationAppSwitchAndCancellation() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([[.text("Typed fallback works.")]])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: FakeDesktop(),
            nativeDesktopObserver: notesNativeObserver()
        ).offeringEveryTool()
        model.setComputerUse(true)
        let agent = try #require(model.agents.first)
        let notesApp = DesktopAppInstance(appName: "Notes", bundleID: "com.apple.Notes", processID: 1200)
        let safariApp = DesktopAppInstance(appName: "Safari", bundleID: "com.apple.Safari", processID: 1999)

        // 1. Denied microphone access -> falls back cleanly to typed input.
        struct MicDenied: LocalizedError { var errorDescription: String? { "Microphone access denied." } }
        model.makeListener = { SyntheticPushToTalkListener(error: MicDenied(), waitForStop: false) }
        model.beginPushToTalk(for: agent.id, intendedApp: notesApp, mode: .guide)
        await eventually {
            if case .failed = model.pushToTalkState { return true }
            return false
        }
        guard case let .failed(reason, fallback) = model.pushToTalkState else {
            Issue.record("Expected failed state with text fallback")
            return
        }
        #expect(reason.contains("Microphone"))
        #expect(fallback)

        // Typed fallback works even after speech failure.
        model.submitDesktopRequest("Where is the title?", to: agent.id, intendedApp: notesApp, mode: .guide)
        await model.waitForReply(agent.id)
        #expect(model.messages(for: agent.id).contains { $0.content.contains("Typed fallback works.") })

        // 2. Silence produces zero messages.
        let countBeforeSilence = model.messages(for: agent.id).count
        model.makeListener = { SyntheticPushToTalkListener(transcript: "   ") }
        model.beginPushToTalk(for: agent.id, intendedApp: notesApp, mode: .guide)
        #expect(await model.releasePushToTalk(currentFrontmostApp: { notesApp }) == .silence)
        #expect(model.messages(for: agent.id).count == countBeforeSilence)

        // 3. Interrupted dictation discards cleanly.
        model.makeListener = { SyntheticPushToTalkListener(error: CancellationError()) }
        model.beginPushToTalk(for: agent.id, intendedApp: notesApp, mode: .guide)
        let interrupted = await model.releasePushToTalk(currentFrontmostApp: { notesApp })
        #expect(interrupted == .silence || interrupted == .cancelled)
        #expect(model.messages(for: agent.id).count == countBeforeSilence)

        // 4. App switch between hold and release stops instead of targeting the wrong app.
        model.makeListener = { SyntheticPushToTalkListener(transcript: "Where is the title?") }
        model.beginPushToTalk(for: agent.id, intendedApp: notesApp, mode: .guide)
        let switched = await model.releasePushToTalk(currentFrontmostApp: { safariApp })
        #expect(switched == .appSwitched(intended: notesApp, current: safariApp))
        #expect(model.messages(for: agent.id).count == countBeforeSilence)

        // 5. Cancellation stops listening immediately and discards transcript.
        let cancelListener = SyntheticPushToTalkListener(transcript: "Do not send this")
        model.makeListener = { cancelListener }
        model.beginPushToTalk(for: agent.id, intendedApp: notesApp, mode: .guide)
        model.cancelPushToTalk()
        #expect(cancelListener.stoppedCount >= 1)
        #expect(model.pushToTalkState == .idle)
        #expect(model.messages(for: agent.id).count == countBeforeSilence)
    }

    @Test func dictatedTextIsNeverInterpretedAsApprovalForAPendingCard() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = DeterministicDesktopFixture()
        let desktop = FakeDesktop()
        desktop.installed = false
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("click_in_app", #"{"app":"Notes","ref":"e4"}"#)],
            [.text("Done.")],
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
        let notesApp = fixture.windowATarget.app

        model.setDesktopMode(.background, for: agent.id)
        model.send("Pin note", to: agent.id)
        await eventually { model.isWaitingForApproval(agent.id) }
        let look = try #require(model.pendingApproval(of: agent.id))
        model.resolveApproval(look.id, approve: true)

        await eventually { model.pendingApproval(of: agent.id)?.activity.kind == .operate }
        let clickCard = try #require(model.pendingApproval(of: agent.id))

        // Person dictates "yes approve run" via push-to-talk while a card is waiting.
        model.makeListener = { SyntheticPushToTalkListener(transcript: "yes approve run") }
        model.beginPushToTalk(for: agent.id, intendedApp: notesApp, mode: .background)
        _ = await model.releasePushToTalk(currentFrontmostApp: { notesApp })

        // The pending approval card MUST NOT have been approved by dictated text!
        #expect(fixture.dispatched.isEmpty)
        #expect(desktop.actions.isEmpty)
        #expect(model.pendingApproval(of: agent.id)?.id == clickCard.id)

        // Clean up by denying the pending card.
        model.resolveApproval(clickCard.id, approve: false)
        await model.waitForReply(agent.id)
        #expect(fixture.dispatched.isEmpty)
        #expect(desktop.actions.isEmpty)
    }
}
