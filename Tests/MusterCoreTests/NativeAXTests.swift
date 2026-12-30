import Foundation
import MusterCore
import Testing

// MARK: Offline AXSystemBridge fake for Phase 1 tests

final class FakeAXSystemBridge: AXSystemBridge, @unchecked Sendable {
    private let lock = NSLock()
    var trusted = true
    var apps: [DesktopAppInstance] = [
        DesktopAppInstance(appName: "Notes", bundleID: "com.apple.Notes", processID: 1200),
        DesktopAppInstance(appName: "CanvasApp", bundleID: "com.example.Canvas", processID: 1300),
    ]
    var windowsByApp: [String: RawAXWindowSnapshot] = [:]
    var readError: (any Error)?
    var readHook: (@Sendable () async -> Void)?

    func isTrusted() -> Bool { lock.withLock { trusted } }
    func runningApps() async throws -> [DesktopAppInstance] {
        guard isTrusted() else { throw DesktopError.notTrusted }
        return lock.withLock { apps }
    }
    func frontmostApp() async throws -> DesktopAppInstance? { lock.withLock { apps.first } }

    func readWindow(
        appName: String,
        preferredTarget: DesktopTarget?,
        maxDepth: Int,
        maxNodes: Int,
        timeout: TimeInterval
    ) async throws -> RawAXWindowSnapshot {
        guard isTrusted() else { throw DesktopError.notTrusted }
        if let hook = lock.withLock({ readHook }) { await hook() }
        if let error = lock.withLock({ readError }) { throw error }
        if let preferred = preferredTarget {
            let matchingApp = lock.withLock { apps.first(where: { $0.processID == preferred.app.processID }) }
            guard matchingApp != nil else {
                throw DesktopError.failed("\(preferred.app.appName) (PID \(preferred.app.processID)) is no longer running.")
            }
        }
        guard let snap = lock.withLock({ windowsByApp[appName.lowercased()] }) else {
            throw DesktopError.failed("\(appName) has no open window to read.")
        }
        return snap
    }
}

@Suite("Phase 1: Native AX observation")
struct NativeAXTests {
    @Test func duplicateLabelsAreDisambiguatedAndScopedToPIDWindowSnapshot() async throws {
        let bridge = FakeAXSystemBridge()
        let app = DesktopAppInstance(appName: "Notes", bundleID: "com.apple.Notes", processID: 1200)
        let window = DesktopWindowID(windowID: "ax:1200:main", title: "Meeting Notes", documentIdentity: "file:///notes/april.txt")
        bridge.windowsByApp["notes"] = RawAXWindowSnapshot(
            app: app,
            window: window,
            root: RawAXNode(
                role: "AXWindow",
                title: "Meeting Notes",
                children: [
                    RawAXNode(role: "AXButton", title: "Delete", actions: ["AXPress"]),
                    RawAXNode(role: "AXButton", title: "Delete", actions: ["AXPress"]),
                    RawAXNode(role: "AXTextField", title: "Title", value: "April", isValueSettable: true),
                ]
            )
        )

        let observer = NativeAXObserver(bridge: bridge)
        #expect(observer.toolURL() == nil)
        #expect(observer.availability() == .ready(backend: .nativeAX, capabilities: [.listApps, .observeAX]))

        let obs = try await observer.observe(app: "Notes", preferredTarget: nil)
        #expect(obs.targetIdentityVerified)
        #expect(obs.target == DesktopTarget(app: app, window: window))
        #expect(obs.controls.count == 3)
        let labels = Set(obs.controls.values.map(\.label))
        #expect(labels.contains("Delete"))
        #expect(labels.contains("Delete (#2)"))
        #expect(labels.contains("Title"))
        for control in obs.controls.values {
            #expect(control.backendRef.hasPrefix("nativeax:1200:ax:1200:main:\(obs.generation.snapshotID):"))
        }
    }

    @Test func appRelaunchChangesPIDAndInvalidatesPreviousTarget() async throws {
        let bridge = FakeAXSystemBridge()
        let appV1 = DesktopAppInstance(appName: "Notes", bundleID: "com.apple.Notes", processID: 1200)
        let winV1 = DesktopWindowID(windowID: "ax:1200:main", title: "Notes")
        bridge.windowsByApp["notes"] = RawAXWindowSnapshot(
            app: appV1,
            window: winV1,
            root: RawAXNode(role: "AXWindow", title: "Notes", children: [RawAXNode(role: "AXButton", title: "New", actions: ["AXPress"])])
        )
        let observer = NativeAXObserver(bridge: bridge)
        let first = try await observer.observe(app: "Notes", preferredTarget: nil)

        // Relaunch with new PID 2500.
        let appV2 = DesktopAppInstance(appName: "Notes", bundleID: "com.apple.Notes", processID: 2500)
        bridge.apps = [appV2]
        bridge.windowsByApp["notes"] = RawAXWindowSnapshot(
            app: appV2,
            window: DesktopWindowID(windowID: "ax:2500:main", title: "Notes"),
            root: RawAXNode(role: "AXWindow", title: "Notes", children: [RawAXNode(role: "AXButton", title: "New", actions: ["AXPress"])])
        )

        // Requesting the old PID fails cleanly.
        await #expect(throws: DesktopError.self) {
            _ = try await observer.observe(app: "Notes", preferredTarget: first.target)
        }
        // Observing fresh produces a distinct PID-scoped ref.
        let second = try await observer.observe(app: "Notes", preferredTarget: nil)
        #expect(second.target.app.processID == 2500)
        #expect(second.control(for: "e1")?.backendRef != first.control(for: "e1")?.backendRef)
    }

    @Test func closedWindowsEmptyTreesProtectedFieldsAndBoundsAreHandledCleanly() async throws {
        let bridge = FakeAXSystemBridge()
        let observer = NativeAXObserver(
            bridge: bridge,
            budgets: DesktopBudgets(maxTreeDepth: 2, maxNodeCount: 5, maxOutlineCharacters: 500)
        )

        // 1. Closed window -> readable error.
        await #expect(throws: DesktopError.self) {
            _ = try await observer.observe(app: "Notes", preferredTarget: nil)
        }

        // 2. Empty / incomplete AX tree -> honest explanation, zero crash.
        let canvasApp = DesktopAppInstance(appName: "CanvasApp", bundleID: "com.example.Canvas", processID: 1300)
        bridge.windowsByApp["canvasapp"] = RawAXWindowSnapshot(
            app: canvasApp,
            window: DesktopWindowID(windowID: "ax:1300:main", title: "Canvas"),
            root: nil
        )
        let emptyObs = try await observer.observe(app: "CanvasApp", preferredTarget: nil)
        #expect(emptyObs.controls.isEmpty)
        #expect(emptyObs.outline.contains("incomplete Accessibility support"))

        // 3. Protected fields redact values BEFORE serialization AND classify sensitivity.
        let notesApp = DesktopAppInstance(appName: "Notes", bundleID: "com.apple.Notes", processID: 1200)
        bridge.windowsByApp["notes"] = RawAXWindowSnapshot(
            app: notesApp,
            window: DesktopWindowID(windowID: "ax:1200:login", title: "Unlock"),
            root: RawAXNode(
                role: "AXWindow",
                title: "Unlock",
                children: [
                    RawAXNode(role: "AXTextField", subrole: "AXSecureTextField", title: "Password", value: "top-secret-pw", isValueSettable: true),
                    RawAXNode(role: "AXTextField", title: "One-time code", value: "998877", isValueSettable: true),
                    RawAXNode(role: "AXGroup", children: [
                        RawAXNode(role: "AXGroup", children: [
                            RawAXNode(role: "AXButton", title: "Too Deep Button", actions: ["AXPress"]),
                        ]),
                    ]),
                ]
            )
        )
        let boundedObs = try await observer.observe(app: "Notes", preferredTarget: nil)
        #expect(!boundedObs.outline.contains("top-secret-pw"))
        #expect(!boundedObs.outline.contains("998877"))
        #expect(boundedObs.outline.contains("[protected:password]"))
        #expect(boundedObs.outline.contains("[protected:otp]"))
        #expect(boundedObs.outline.contains("truncated"))
        for control in boundedObs.controls.values where control.sensitivity.requiresHandOver {
            #expect(control.value == nil)
        }
    }

    @Test func deniedPermissionAndUnresponsiveAppFailClosed() async throws {
        let bridge = FakeAXSystemBridge()
        bridge.trusted = false
        let observer = NativeAXObserver(bridge: bridge)
        #expect(observer.availability().isMissingAccessibility)
        await #expect(throws: DesktopError.notTrusted) {
            _ = try await observer.observe(app: "Notes", preferredTarget: nil)
        }

        // Unresponsive app hits operationTimeout via DesktopSessionController with injected clock.
        bridge.trusted = true
        let clock = MutableDesktopClock()
        let hungGate = ControlledGate()
        bridge.readHook = { await hungGate.enterAndWaitForRelease() }
        let timedObserver = NativeAXObserver(
            bridge: bridge,
            budgets: DesktopBudgets(maxReadRetries: 0, operationTimeout: 3),
            clock: { clock.now }
        )
        let controller = await MainActor.run {
            DesktopSessionController(
                observer: timedObserver,
                budgets: DesktopBudgets(maxReadRetries: 0, operationTimeout: 3),
                clock: { clock.now },
                waitUntil: { deadline in await clock.waitUntil(deadline) }
            )
        }
        let session = await MainActor.run { controller.startSession(agentID: UUID(), mode: .guide) }
        let task = Task { @MainActor in
            await controller.observe(sessionID: session.id, app: "Notes", readConsentGranted: true)
        }
        await hungGate.waitUntilEntered()
        clock.advance(by: 4)
        let result = await task.value
        guard case .blocked(.cancelled) = result else {
            Issue.record("Expected unresponsive app to time out and cancel, got \(result)")
            return
        }
        hungGate.release()
    }

    @MainActor
    @Test func nativeReadsWorkInAppModelWithoutLegacyCLIAndNeverMixBackendRefs() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = StateStore(fileURL: dir.appendingPathComponent("state.json"))

        // Legacy CLI is NOT installed, while native AX observer IS ready.
        let legacyMissing = FakeDesktop()
        legacyMissing.installed = false
        let bridge = FakeAXSystemBridge()
        let notesApp = DesktopAppInstance(appName: "Notes", bundleID: "com.apple.Notes", processID: 1200)
        bridge.windowsByApp["notes"] = RawAXWindowSnapshot(
            app: notesApp,
            window: DesktopWindowID(windowID: "ax:1200:main", title: "Meeting Notes"),
            root: RawAXNode(
                role: "AXWindow",
                title: "Meeting Notes",
                children: [RawAXNode(role: "AXTextField", title: "Title", value: "April", isValueSettable: true)]
            )
        )
        let native = NativeAXObserver(bridge: bridge)

        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("click_in_app", #"{"app":"Notes","ref":"e1"}"#)],
            [.text("Read natively without CLI.")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: legacyMissing,
            nativeDesktopObserver: native
        ).offeringEveryTool()

        // Settings status separates Accessibility from optional legacy CLI installation.
        #expect(model.desktopStatus.accessibilityGranted)
        #expect(model.desktopStatus.canReadNatively)
        #expect(!model.desktopStatus.legacyCLIInstalled)
        #expect(!model.isComputerUseOn) // Off until explicitly enabled.

        model.setComputerUse(true)
        let agent = try #require(model.agents.first)
        model.send("read notes", to: agent.id)
        await eventually { model.isWaitingForApproval(agent.id) }
        let look = try #require(model.pendingApproval(of: agent.id))
        model.resolveApproval(look.id, approve: true)
        await model.waitForReply(agent.id)

        // Native look succeeded without agent-desktop CLI.
        #expect(provider.received[1].turns.last?.content?.contains("textfield “Title” = April [e1]") == true)
        // Attempting to act on a native ref never crossed over to legacy CLI.
        #expect(legacyMissing.actions.isEmpty)
        #expect(provider.received[2].turns.last?.content?.contains("read-only native Accessibility") == true)
    }

    @Test func largeWebPageSkipsEmptyGroupsReachesDeepTweetsAndNeverDoubleTruncates() async throws {
        let bridge = FakeAXSystemBridge()
        let chrome = DesktopAppInstance(appName: "Google Chrome", bundleID: "com.google.Chrome", processID: 4200)
        let window = DesktopWindowID(windowID: "ax:4200:x", title: "sam altman - Search / X - Google Chrome")
        bridge.apps = [chrome]

        // Build >950 raw nodes of empty React-style wrapper groups + Chrome tabs + Back button,
        // followed by a tweet nested 30 levels deep (previously lost to 800-node & 24-depth caps
        // and buried under empty `group` leaf lines).
        var earlyChrome: [RawAXNode] = (0..<180).map { i in
            RawAXNode(role: "AXGroup", children: [
                RawAXNode(role: "AXGroup", children: []),
                RawAXNode(role: "AXGroup", children: [
                    RawAXNode(role: "AXGenericElement", children: []),
                    RawAXNode(role: "AXGroup", children: [
                        RawAXNode(role: "AXGroup", children: i == 179 ? [
                            RawAXNode(role: "AXButton", title: "Volver", actions: ["AXPress"]),
                        ] : []),
                    ]),
                ]),
            ])
        }

        // Tweet link nested 30 levels deep inside empty AXGroup wrappers.
        var tweetSubtree = RawAXNode(
            role: "AXLink",
            title: "Clavicular",
            actions: ["AXPress"],
            children: [
                RawAXNode(role: "AXStaticText", value: "Sam Altman posted about AGI today"),
            ]
        )
        for _ in 0..<28 {
            tweetSubtree = RawAXNode(role: "AXGroup", children: [tweetSubtree])
        }
        earlyChrome.append(tweetSubtree)

        bridge.windowsByApp["google chrome"] = RawAXWindowSnapshot(
            app: chrome,
            window: window,
            root: RawAXNode(role: "AXWindow", title: window.title, children: earlyChrome)
        )

        let observer = NativeAXObserver(bridge: bridge)
        let obs = try await observer.observe(app: "Google Chrome", preferredTarget: nil)

        #expect(obs.outline.contains("button “Volver”"))
        #expect(obs.outline.contains("link “Clavicular”"))
        #expect(obs.outline.contains("Sam Altman posted about AGI today"))
        // Zero bare empty `group` or `genericelement` lines polluting the outline.
        let bareLines = obs.outline
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        #expect(!bareLines.contains("group"))
        #expect(!bareLines.contains("genericelement"))

        // Even when a huge page fills `maxOutlineCharacters` and appends its truncation footer,
        // the outline stays <= `maxOutlineCharacters` (and <= `ToolOutput.inlineLimit`) so
        // `ToolOutput.bounded` never double-truncates it, while coverage stays honestly incomplete.
        let hugeChildren = (0..<400).map { i in
            RawAXNode(
                role: "AXLink",
                title: "Post #\(i) discussing Sam Altman and Clavicular in detail with extra words",
                actions: ["AXPress"]
            )
        }
        bridge.windowsByApp["google chrome"] = RawAXWindowSnapshot(
            app: chrome,
            window: window,
            root: RawAXNode(role: "AXWindow", title: window.title, children: hugeChildren)
        )
        let hugeObs = try await observer.observe(app: "Google Chrome", preferredTarget: nil)
        #expect(hugeObs.coverage.truncatedByTextLimit)
        #expect(!hugeObs.coverage.isComplete)
        #expect(hugeObs.outline.contains("… (truncated at"))
        #expect(hugeObs.outline.count <= DesktopBudgets.initial.maxOutlineCharacters)

        let spillDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: spillDir) }
        let spill = ToolSpill(root: spillDir)
        #expect(ToolOutput.bounded(hugeObs.outline, tool: "look_at_app", spill: spill) == hugeObs.outline)
    }

    @Test func buildObservationDeduplicatesChildStaticTextCollapsesNewlinesAndSkipsUnlabeledGroupRefs() throws {
        let chrome = DesktopAppInstance(appName: "Google Chrome", bundleID: "com.google.Chrome", processID: 4300)
        let window = DesktopWindowID(windowID: "ax:4300:airbnb", title: "Airbnb")
        let target = DesktopTarget(app: chrome, window: window)
        let raw = RawAXWindowSnapshot(
            app: chrome,
            window: window,
            root: RawAXNode(
                role: "AXWindow",
                title: "Airbnb",
                children: [
                    // Unlabeled wrapper group with delegated AXPress should NOT waste a ref.
                    RawAXNode(role: "AXGroup", actions: ["AXPress"], children: [
                        RawAXNode(
                            role: "AXLink",
                            title: "Ir al contenido",
                            actions: ["AXPress"],
                            children: [
                                // Exact duplicate of parent label -> deduplicated.
                                RawAXNode(role: "AXStaticText", value: "Ir al contenido"),
                            ]
                        ),
                        RawAXNode(
                            role: "AXPopUpButton",
                            title: "Traductor de Google\n\nHaz clic para traducir",
                            actions: ["AXPress"]
                        ),
                        // Labeled clickable group MUST keep its ref.
                        RawAXNode(role: "AXGroup", title: "Video", actions: ["AXPress"], children: [
                            RawAXNode(role: "AXStaticText", value: "Preview"),
                        ]),
                    ]),
                ]
            )
        )
        let obs = NativeAXObserver.buildObservation(
            from: raw,
            target: target,
            generation: DesktopSnapshotGeneration(backend: .nativeAX, snapshotID: "n1", sequence: 1, capturedAt: .now)
        )

        #expect(obs.outline.contains("link “Ir al contenido” [e1]"))
        #expect(!obs.outline.contains("statictext = Ir al contenido"))
        #expect(obs.outline.contains("popupbutton “Traductor de Google Haz clic para traducir” [e2]"))
        #expect(obs.outline.contains("group “Video” [e3]"))
        #expect(obs.outline.contains("statictext = Preview"))
        #expect(obs.controls.count == 3)
    }
}
