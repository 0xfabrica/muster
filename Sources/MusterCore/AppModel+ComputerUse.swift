import Foundation

/// Thread-safe cache of protected AX control bounds per target window so `GuardedDesktopCapturer`
/// always derives sensitive regions from fresh Accessibility observations (ADR 0058).
final class DesktopSensitiveRegionCache: @unchecked Sendable {
    private let lock = NSLock()
    private var regionsByTarget: [DesktopTarget: [DesktopRect]] = [:]

    func update(from observation: DesktopObservation) {
        let sensitive = observation.sensitiveControls
        var rects: [DesktopRect] = []
        for control in sensitive {
            if let bounds = control.bounds {
                rects.append(bounds)
            } else {
                // Unknown bounds on a protected control: fail closed across the whole coordinate space.
                rects.append(DesktopRect(x: -1_000_000, y: -1_000_000, width: 2_000_000, height: 2_000_000))
            }
        }
        lock.withLock {
            regionsByTarget[observation.target] = rects
        }
    }

    func regions(for target: DesktopTarget) -> [DesktopRect] {
        lock.withLock {
            // If no fresh observation is cached for this target, fail closed.
            regionsByTarget[target] ?? [DesktopRect(x: -1_000_000, y: -1_000_000, width: 2_000_000, height: 2_000_000)]
        }
    }

    func hasObservedSensitiveRegions(for target: DesktopTarget) -> Bool {
        lock.withLock {
            guard let rects = regionsByTarget[target] else { return false }
            return !rects.isEmpty
        }
    }

    func clear(for target: DesktopTarget? = nil) {
        lock.withLock {
            if let target {
                regionsByTarget[target] = nil
            } else {
                regionsByTarget.removeAll()
            }
        }
    }
}

/// Routes `AppModel`'s single shared `DesktopCoordinator` to the native Accessibility backend when
/// available, or falls back to the legacy CLI adapter without ever mixing refs across backends.
final class RoutingDesktopBackend: DesktopObserver, DesktopExecutor, @unchecked Sendable {
    private let nativeObserver: any DesktopObserver
    private let nativeExecutor: any DesktopExecutor
    private let capturer: any DesktopCapturer
    private let legacyAdapter: LegacyDesktopAdapter

    init(
        nativeObserver: any DesktopObserver,
        nativeExecutor: any DesktopExecutor,
        capturer: any DesktopCapturer,
        legacyReader: any DesktopReader,
        clock: @escaping @Sendable () -> Date
    ) {
        self.nativeObserver = nativeObserver
        self.nativeExecutor = nativeExecutor
        self.capturer = capturer
        self.legacyAdapter = LegacyDesktopAdapter(reader: legacyReader, clock: clock)
    }

    private var usesNative: Bool { nativeObserver.availability().isReady }

    var backendKind: DesktopBackendKind {
        usesNative ? nativeObserver.backendKind : legacyAdapter.backendKind
    }

    var capabilities: DesktopCapabilities {
        if usesNative {
            var caps = nativeObserver.capabilities
            if nativeExecutor.backendKind == nativeObserver.backendKind {
                if nativeExecutor.supportedModes.contains(.background) { caps.insert(.actAX) }
                if nativeExecutor.supportedModes.contains(.drive) { caps.insert(.physicalInput) }
            }
            if capturer.supportsCapture { caps.insert(.captureWindow) }
            return caps
        }
        return legacyAdapter.capabilities
    }

    var supportedModes: Set<DesktopMode> {
        usesNative ? nativeExecutor.supportedModes : legacyAdapter.supportedModes
    }

    func availability() -> DesktopAvailability {
        let native = nativeObserver.availability()
        if native.isReady {
            return .ready(backend: nativeObserver.backendKind, capabilities: capabilities)
        }
        return legacyAdapter.availability()
    }

    func openApps() async throws -> [DesktopAppInstance] {
        usesNative ? try await nativeObserver.openApps() : try await legacyAdapter.openApps()
    }

    func resolveTarget(app: String, preferredTarget: DesktopTarget?) async throws -> DesktopTarget? {
        usesNative
            ? try await nativeObserver.resolveTarget(app: app, preferredTarget: preferredTarget)
            : try await legacyAdapter.resolveTarget(app: app, preferredTarget: preferredTarget)
    }

    func observe(app: String, preferredTarget: DesktopTarget?) async throws -> DesktopObservation {
        usesNative
            ? try await nativeObserver.observe(app: app, preferredTarget: preferredTarget)
            : try await legacyAdapter.observe(app: app, preferredTarget: preferredTarget)
    }

    func execute(
        _ request: DesktopOperationRequest,
        control: DesktopControl?,
        mode: DesktopMode
    ) async throws -> DesktopExecutionReport {
        if request.generation.backend == nativeExecutor.backendKind, usesNative {
            return try await nativeExecutor.execute(request, control: control, mode: mode)
        }
        if request.generation.backend == legacyAdapter.backendKind {
            return try await legacyAdapter.execute(request, control: control, mode: mode)
        }
        throw DesktopError.unsupportedCapability("backend mismatch for \(mode.displayName)")
    }
}

/// Computer use: looking at and operating other apps, a step at a time, each with its card (ADR
/// 0023 to 0025, 0058).
extension AppModel {
    // MARK: Shared coordinator and router

    /// Single shared `DesktopCoordinator` owning every Other apps session, lock, handover suspension
    /// and budget check across the crew (Phase 4, ADR 0058).
    public var desktopCoordinator: DesktopCoordinator {
        if let existing = _desktopCoordinator { return existing }
        let backend = RoutingDesktopBackend(
            nativeObserver: nativeDesktopObserver,
            nativeExecutor: nativeDesktopExecutor,
            capturer: desktopCapturer,
            legacyReader: desktop,
            clock: clock
        )
        let controller = DesktopSessionController(
            observer: backend,
            capturer: desktopCapturer,
            executor: backend,
            budgets: .initial,
            clock: clock,
            waitUntil: desktopWaitUntil,
            isEnabled: { [weak self] in self?.rest.computerUse ?? false },
            revalidateTarget: { expected in
                // Revalidate against the app's CURRENT active window and document (never force
                // `preferredTarget: expected` when focus/document changed during approval).
                try? await backend.resolveTarget(app: expected.app.appName, preferredTarget: nil)
            }
        )
        let coordinator = DesktopCoordinator(controller: controller)
        _desktopCoordinator = coordinator
        return coordinator
    }

    /// Single shared MCP bridge and routine policy router backed by `desktopCoordinator` (Phase 7).
    public var desktopRouter: DesktopBridgeAndRoutineRouter {
        if let existing = _desktopRouter { return existing }
        let router = DesktopBridgeAndRoutineRouter(
            coordinator: desktopCoordinator,
            clock: clock,
            waitUntil: desktopWaitUntil
        )
        _desktopRouter = router
        return router
    }

    // MARK: Computer use

    public var isComputerUseOn: Bool { rest.computerUse }

    /// Structured availability of the configured Other apps backend, independent of `toolURL()` (ADR 0058).
    public var desktopAvailability: DesktopAvailability {
        desktopCoordinator.controller.observer.availability()
    }

    /// Reports native Accessibility permission and optional legacy `agent-desktop` CLI installation separately (Phase 1).
    public var desktopStatus: DesktopBackendStatus {
        let native = nativeDesktopObserver.availability()
        let legacy = desktop.availability()
        let accessibilityGranted = desktop.isTrusted() || native.isReady
        let legacyInstalled = desktop.backendKind == .legacyCLI ? (desktop.toolURL() != nil) : false
        return DesktopBackendStatus(
            accessibilityGranted: accessibilityGranted,
            nativeAvailability: native,
            legacyCLIInstalled: legacyInstalled,
            legacyAvailability: legacy
        )
    }

    /// The active Other apps mode for `agentID`, or nil when running outside desktop modes.
    public func desktopMode(for agentID: UUID) -> DesktopMode? { desktopModes[agentID] }

    /// Sets or clears the Other apps mode for `agentID`. Changing mode advances the teammate's
    /// desktop generation, denies pending desktop cards, and clears cached looks and grants (ADR 0058).
    public func setDesktopMode(_ mode: DesktopMode?, for agentID: UUID) {
        guard desktopModes[agentID] != mode, mode == nil || worksOnThisMac(agentID) else { return }
        desktopModes[agentID] = mode
        invalidateDesktopSession(for: agentID, dismissOverlay: true)
        if let mode, rest.computerUse {
            let session = desktopCoordinator.startSession(agentID: agentID, mode: mode)
            activeDesktopSessions[agentID] = session.id
        }
    }

    public func setComputerUse(_ on: Bool) {
        state.computerUse = on
        if !on {
            endAllDesktopSessions()
            handleComputerUseDisabled()
        }
        save()
    }

    /// Releases a teammate's desktop mode, coordinator session, bridge grant, cached looks, window
    /// read grants and pending approval cards (ADR 0058).
    func endDesktopSession(for agentID: UUID, clearMode: Bool = true, dismissOverlay: Bool = true) {
        if clearMode {
            desktopModes[agentID] = nil
        }
        invalidateDesktopSession(for: agentID, dismissOverlay: dismissOverlay)
    }

    /// Invalidates cached looks, read grants, coordinator session, bridge grant and pending desktop
    /// approval cards for one teammate, advancing its generation so any late result is rejected (ADR 0058).
    func invalidateDesktopSession(for agentID: UUID, dismissOverlay: Bool = true) {
        desktopGenerations[agentID, default: 0] &+= 1
        if let bridgeSessionID = activeBridgeGrantIDs.removeValue(forKey: agentID) {
            desktopRouter.closeBridgeSession(bridgeSessionID, reason: "Desktop session ended.")
        }
        if let sessionID = activeDesktopSessions.removeValue(forKey: agentID) {
            desktopCoordinator.stopSession(sessionID, reason: "Desktop session invalidated.")
        }
        lookAllowedTargets[agentID] = nil
        lookAllowed[agentID] = nil
        looks[agentID] = nil
        typedLooks[agentID] = nil
        sessionDesktopBackend[agentID] = nil
        activeDesktopApps[agentID] = nil
        if dismissOverlay, activeDesktopOverlay?.agentID == agentID {
            activeDesktopOverlay = nil
        }
        let pending = pendingDesktopApprovals.removeValue(forKey: agentID) ?? []
        for cardID in pending {
            resolveApproval(cardID, approve: false)
        }
    }

    /// Only current desktop work is affected. Past generations also include ordinary chats.
    private var activeDesktopAgentIDs: Set<UUID> {
        Set(desktopModes.keys)
            .union(sessionDesktopBackend.keys)
            .union(activeDesktopApps.keys)
            .union(activeDesktopSessions.keys)
            .union(activeBridgeGrantIDs.keys)
            .union(lookAllowedTargets.keys)
            .union(lookAllowed.keys)
            .union(looks.keys)
            .union(pendingDesktopApprovals.keys)
    }

    func endAllDesktopSessions() {
        if pttToken != nil, pttTargetMode != nil { cancelPushToTalk() }
        for agentID in activeDesktopAgentIDs {
            runs[agentID]?.cancel()
            steering[agentID] = nil
            endDesktopSession(for: agentID, clearMode: true, dismissOverlay: true)
        }
        desktopCoordinator.emergencyStop(reason: "Other apps turned off.")
        desktopSensitiveRegions.clear()
        activeDesktopOverlay = nil
        if let guarded = desktopCapturer as? GuardedDesktopCapturer {
            guarded.clearTransientState()
        }
    }

    func invalidateAllDesktopSessions() {
        endAllDesktopSessions()
    }

    /// Emergency stop (double Escape or Stop button): halts all desktop sessions, invalidates grants
    /// and pending cards, dismisses overlays and cancels affected desktop work while preserving
    /// unrelated conversations (Phase 2, ADR 0058).
    public func emergencyStopDesktopSessions(reason: String = "Stopped by you") {
        if liveSession != nil {
            stopLive(reason: reason)
        }
        cancelPushToTalk()
        activeDesktopOverlay = nil
        var hadInFlightAction = false
        for agentID in activeDesktopAgentIDs {
            let wasActing = messages(for: agentID).contains {
                $0.activity?.kind == .operate && $0.activity?.status == .running
            }
            if wasActing { hadInFlightAction = true }
            endDesktopSession(for: agentID, clearMode: true, dismissOverlay: true)
            runs[agentID]?.cancel()
            steering[agentID] = nil
        }
        desktopCoordinator.emergencyStop(reason: reason)
        desktopSensitiveRegions.clear()
        if let guarded = desktopCapturer as? GuardedDesktopCapturer {
            guarded.clearTransientState()
        }
        lastDesktopStopNotice = hadInFlightAction
            ? "\(reason). An action already in flight may have completed; check the target app before continuing."
            : reason
    }

    public func dismissDesktopOverlay() {
        activeDesktopOverlay = nil
    }

    /// Consistent coordinator session mode for a teammate: explicit mode when set, otherwise
    /// `.background` when a native executor is available so native-only ordinary chat keeps one
    /// consistent session across `look_at_app` -> `operate`, or `.guide` when read-only.
    private func coordinatorSessionMode(for mode: DesktopMode?) -> DesktopMode {
        if let mode { return mode }
        return nativeDesktopExecutor.supportedModes.contains(.background) ? .background : .guide
    }

    /// Ensures a coordinator session exists for `agentID` in `mode`, starting one if needed.
    @discardableResult
    func ensureDesktopSession(for agentID: UUID, mode: DesktopMode) -> UUID {
        if let existing = activeDesktopSessions[agentID],
           let session = desktopCoordinator.controller.session(existing),
           session.state.isActive,
           session.mode == mode {
            return existing
        }
        let session = desktopCoordinator.startSession(agentID: agentID, mode: mode)
        activeDesktopSessions[agentID] = session.id
        return session.id
    }

    private func isDesktopGenerationCurrent(_ generation: UInt64, mode: DesktopMode?, for agentID: UUID) -> Bool {
        rest.computerUse
            && !Task.isCancelled
            && desktopGenerations[agentID, default: 0] == generation
            && desktopModes[agentID] == mode
    }

    /// Displays an approval or activity card and waits for the person's response.
    /// During a routine run, applies `routineDesktopWaitTimeout` so an unattended routine expires
    /// cleanly without ever touching the desktop (Phase 7).
    func showDesktopCard(_ activity: Activity, to agentID: UUID, asking: Bool) async -> ChatMessage? {
        var activity = activity
        activity.status = asking ? .waiting : .running
        if asking { activity.asked = true }
        let card = addCard(activity, to: agentID)
        guard asking else { return card }
        pendingDesktopApprovals[agentID, default: []].insert(card.id)
        defer {
            pendingDesktopApprovals[agentID]?.remove(card.id)
            if pendingDesktopApprovals[agentID]?.isEmpty == true {
                pendingDesktopApprovals[agentID] = nil
            }
        }
        save()

        let isRoutine = activeRoutineRun[agentID] != nil
        let approved: Bool
        if isRoutine {
            let timeout = routineDesktopWaitTimeout
            let deadline = clock().addingTimeInterval(timeout)
            let waitUntil = desktopWaitUntil
            let cardID = card.id
            let timerTask = Task { @MainActor [weak self] in
                await waitUntil(deadline)
                guard !Task.isCancelled, let self, self.approvals[cardID] != nil else { return }
                self.resolveApproval(cardID, approve: false)
                self.updateMessage(cardID, in: agentID) {
                    $0.activity?.status = .denied
                    $0.activity?.output = "Expired with no person present."
                }
            }
            approved = await requestApproval(for: card.id, agentID: agentID)
            timerTask.cancel()
        } else {
            approved = await requestApproval(for: card.id, agentID: agentID)
        }

        guard approved else {
            updateMessage(card.id, in: agentID) { $0.activity?.status = .denied }
            return nil
        }
        return card
    }

    static let computerTools: [ToolSpec] = [
        ToolSpec(
            name: "list_open_apps",
            description: "List the apps open on the person's Mac, by name.",
            parameters: .object(["type": .string("object"), "properties": .object([:])])
        ),
        ToolSpec(
            name: "look_at_app",
            description: "Read what an open app shows: its front window's controls and text, as an outline with a ref like [e8] on each control you can act on. The person approves each window once per answer; switching windows asks again. Look again after every step: refs only work on the latest look.",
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
            name: "capture_window",
            description: "Take one on-demand screenshot (cropped with x/y/width/height, or explicit full window when none are supplied) of the currently authorized window when Accessibility text is not enough. Requires separate capture consent matching the scope and, for remote models, separate provider consent. Blocked over protected fields; advisory only; never persisted.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "app": .object(["type": .string("string")]),
                    "reason": .object(["type": .string("string"), "description": .string("Why a visual capture is needed.")]),
                    "x": .object(["type": .string("number")]),
                    "y": .object(["type": .string("number")]),
                    "width": .object(["type": .string("number")]),
                    "height": .object(["type": .string("number")]),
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
            description: "Type text into a field from your latest look at the app, after the person approves. Set submit=true to submit a browser address bar or search input via AXConfirm. Never type passwords or card numbers: ask the person to do that themselves.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "app": .object(["type": .string("string")]),
                    "ref": .object(["type": .string("string"), "description": .string("The field's ref from the look, e.g. e2.")]),
                    "text": .object(["type": .string("string")]),
                    "submit": .object(["type": .string("boolean"), "description": .string("Optional: set true to perform AXConfirm after typing (e.g. address bar or search field).")]),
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
        ToolSpec(
            name: "point_at_control",
            description: "Highlight a control from your latest look at the app in Guide mode without changing anything.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "app": .object(["type": .string("string")]),
                    "ref": .object(["type": .string("string"), "description": .string("The control's ref from the look, e.g. e1.")]),
                    "caption": .object(["type": .string("string"), "description": .string("Short explanation shown beside the highlighted control.")]),
                ]),
                "required": .array([.string("app"), .string("ref")]),
            ]),
            mayRunInParallel: true
        ),
        ToolSpec(
            name: "preview_action",
            description: "Preview a proposed edit or click on a control from your latest look without executing anything. Never counts as approval.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "app": .object(["type": .string("string")]),
                    "ref": .object(["type": .string("string")]),
                    "proposed_value": .object(["type": .string("string"), "description": .string("Proposed new value when previewing an edit.")]),
                    "summary": .object(["type": .string("string"), "description": .string("Short summary of the expected effect.")]),
                ]),
                "required": .array([.string("app"), .string("ref"), .string("summary")]),
            ]),
            mayRunInParallel: true
        ),
    ]

    func useComputer(_ call: ToolCall, as agent: Agent) async -> ToolExecutionResult {
        guard rest.computerUse else {
            return .text("Computer use is off. Ask \(userName) to switch it on in Settings ▸ Mac apps.")
        }
        let generation = desktopGenerations[agent.id, default: 0]
        let mode = desktopModes[agent.id]

        // Routines can never automatically run experimental Drive mode (Phase 7).
        if activeRoutineRun[agent.id] != nil, mode == .drive {
            return .text("Routines cannot enable Drive mode automatically.")
        }

        struct Arguments: Decodable {
            let app: String?; let reason: String?; let ref: String?; let text: String?
            let keys: String?; let task: String?; let caption: String?; let proposed_value: String?; let summary: String?
            let submit: Bool?
            let x: Double?; let y: Double?; let width: Double?; let height: Double?
        }
        let arguments = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8))

        if call.name == "list_open_apps" {
            let startTakeoverEpoch = desktopCoordinator.controller.takeoverEpoch
            let card = addCard(Activity(kind: .openApps, subject: "Looked at which apps are open"), to: agent.id)
            do {
                let backend = selectDesktopBackend(for: agent.id, mode: mode)
                let apps: [String]
                if backend == .nativeAX || backend == .fixture {
                    guard nativeDesktopObserver.availability().isReady else {
                        settle(card.id, of: agent.id, .failed, output: "Native Accessibility backend is unavailable.")
                        return .text("Native Accessibility backend is unavailable; refusing to downgrade to legacy CLI.")
                    }
                    let instances = try await nativeDesktopObserver.openApps()
                    apps = Array(Set(instances.map(\.appName))).sorted {
                        $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
                    }
                } else {
                    apps = try await desktop.openApps()
                }
                guard isDesktopGenerationCurrent(generation, mode: mode, for: agent.id),
                      !desktopCoordinator.controller.isHandOverSuspended,
                      desktopCoordinator.controller.takeoverEpoch == startTakeoverEpoch else {
                    settle(card.id, of: agent.id, .denied, output: nil)
                    return .text("The desktop session changed or handover occurred while listing open apps; discarded.")
                }
                let output = apps.isEmpty ? "No apps are open." : apps.joined(separator: "\n")
                settle(card.id, of: agent.id, .done, output: output)
                return .text(output)
            } catch {
                return .text(failComputer(card.id, agent.id, error))
            }
        }

        let app = arguments?.app?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !app.isEmpty else { return .text("\(call.name) needs the app's name.") }

        if call.name == "point_at_control" {
            return .text(highlightControl(
                in: app, ref: arguments?.ref, caption: arguments?.caption, proposedValue: nil,
                mode: .guide, generation: generation, expectedMode: mode, as: agent
            ))
        }
        if call.name == "preview_action" {
            return .text(highlightControl(
                in: app, ref: arguments?.ref, caption: arguments?.summary, proposedValue: arguments?.proposed_value,
                mode: .preview, generation: generation, expectedMode: mode, as: agent
            ))
        }
        if call.name == "hand_over" {
            return .text(await handOver(app, task: arguments?.task, generation: generation, mode: mode, as: agent))
        }
        if call.name == "capture_window" {
            let cropResult = Self.parseCropArguments(
                rawJSON: call.arguments,
                x: arguments?.x,
                y: arguments?.y,
                width: arguments?.width,
                height: arguments?.height
            )
            switch cropResult {
            case let .invalid(message):
                return .text(message)
            case .explicitFullWindow:
                return await captureWindow(
                    in: app, crop: nil, reason: arguments?.reason,
                    generation: generation, mode: mode, as: agent
                )
            case let .validCrop(rect):
                return await captureWindow(
                    in: app, crop: rect, reason: arguments?.reason,
                    generation: generation, mode: mode, as: agent
                )
            }
        }
        if call.name != "look_at_app" {
            return .text(await operate(
                call.name,
                in: app,
                arguments: (arguments?.ref, arguments?.text, arguments?.keys, arguments?.reason, arguments?.submit ?? false),
                generation: generation,
                mode: mode,
                as: agent
            ))
        }

        return .text(await lookAtApp(app, reason: arguments?.reason, generation: generation, mode: mode, as: agent))
    }

    private enum CropParseResult {
        case explicitFullWindow
        case validCrop(DesktopRect)
        case invalid(String)
    }

    /// Strict crop parser: if ANY crop coordinate key is present (even null/wrong-typed/zero/negative),
    /// ALL four (`x`, `y`, `width`, `height`) must be valid finite numbers with positive `width` and
    /// `height`. Never silently expands a malformed or partial crop into a full-window capture (ADR 0058).
    private static func parseCropArguments(
        rawJSON: String,
        x: Double?,
        y: Double?,
        width: Double?,
        height: Double?
    ) -> CropParseResult {
        let cropKeys: Set<String> = ["x", "y", "width", "height"]
        let rawKeys: Set<String>
        if let object = (try? JSONSerialization.jsonObject(with: Data(rawJSON.utf8))) as? [String: Any] {
            rawKeys = Set(object.keys)
        } else {
            rawKeys = []
        }
        let hasAnyCropKey = !rawKeys.isDisjoint(with: cropKeys) || x != nil || y != nil || width != nil || height != nil
        guard hasAnyCropKey else {
            return .explicitFullWindow
        }
        let maxCoord = DesktopVisionPolicy.maxSafeCoordinate
        guard let x, let y, let width, let height,
              x.isFinite, y.isFinite, width.isFinite, height.isFinite,
              abs(x) <= maxCoord, abs(y) <= maxCoord,
              width > 0, height > 0,
              width <= maxCoord, height <= maxCoord else {
            return .invalid("Invalid crop arguments: provide finite in-range x, y, width (> 0) and height (> 0). Refusing to expand to a full-window capture.")
        }
        return .validCrop(DesktopRect(x: x, y: y, width: width, height: height))
    }

    // MARK: Observation (window-bound read consent + pre-read metadata check)

    private func lookAtApp(
        _ app: String,
        reason: String?,
        generation: UInt64,
        mode: DesktopMode?,
        as agent: Agent
    ) async -> String {
        // Never observe while any teammate has handed control over to the person (ADR 0025, 0058).
        if desktopCoordinator.controller.isHandOverSuspended {
            return "Desktop observation is suspended while \(userName) has control of an app. Wait until they finish."
        }
        let startTakeoverEpoch = desktopCoordinator.controller.takeoverEpoch

        let backend = selectDesktopBackend(for: agent.id, mode: mode)
        let usesNativeCoordinator = (backend == .nativeAX) || (backend == .fixture)
        if usesNativeCoordinator, !nativeDesktopObserver.availability().isReady {
            return "Native Accessibility backend became unavailable; refusing to downgrade to legacy CLI."
        }
        let usesCoordinator = usesNativeCoordinator || (mode != nil) || (activeRoutineRun[agent.id] != nil)

        if usesCoordinator {
            let availability = desktopCoordinator.controller.observer.availability()
            guard availability.isReady, availability.capabilities.contains(.observeAX) else {
                return "Other apps cannot read \(app) right now: backend is unavailable or lacks Accessibility permission."
            }

            let effectiveMode = coordinatorSessionMode(for: mode)
            let sessionID = ensureDesktopSession(for: agent.id, mode: effectiveMode)

            // Step 1: Resolve process + window + document metadata BEFORE reading any window contents
            // so unauthorized windows are NEVER read if the person switched windows (ADR 0058).
            let resolvedTarget: DesktopTarget?
            do {
                resolvedTarget = try await desktopCoordinator.controller.observer.resolveTarget(
                    app: app, preferredTarget: nil
                )
            } catch {
                let card = addCard(Activity(kind: .lookAt, subject: app, reason: reason, app: app), to: agent.id)
                return failComputer(card.id, agent.id, error)
            }

            guard isDesktopGenerationCurrent(generation, mode: mode, for: agent.id) else {
                return "The desktop session changed before reading \(app); nothing was read."
            }
            if desktopCoordinator.controller.isHandOverSuspended || desktopCoordinator.controller.takeoverEpoch != startTakeoverEpoch {
                return "Desktop observation was invalidated by handover; nothing was read."
            }

            // Step 2: Check exact target consent (or an active, unmuted, Live-owned turn's bounded grant).
            let liveSessionGranted = hasActiveLiveSafeDesktopGrant(
                for: agent.id,
                desktopGeneration: generation,
                mode: mode,
                forMutation: false,
                targetApp: app,
                targetBundleID: resolvedTarget?.app.bundleID
            )
            let allowedTargets = lookAllowedTargets[agent.id] ?? []
            let alreadyConsented: Bool
            if liveSessionGranted {
                alreadyConsented = true
            } else if let resolvedTarget {
                alreadyConsented = allowedTargets.contains(resolvedTarget)
            } else {
                alreadyConsented = false
            }

            let consentDetail = DesktopConsentDetail(
                purpose: .readWindow,
                appName: app,
                windowTitle: resolvedTarget?.window.title,
                documentIdentity: resolvedTarget?.window.documentIdentity,
                scopeSummary: "Accessibility text & controls",
                durationSummary: liveSessionGranted ? "This Live session" : "This answer only"
            )
            let cardSubject = consentDetail.targetLine

            guard let card = await showDesktopCard(
                Activity(
                    kind: .lookAt,
                    subject: cardSubject,
                    reason: reason,
                    app: app,
                    desktopConsent: consentDetail
                ),
                to: agent.id,
                asking: !alreadyConsented
            ) else {
                if activeRoutineRun[agent.id] != nil {
                    desktopCoordinator.stopSession(sessionID, reason: "Routine desktop request denied or expired.")
                    activeDesktopSessions[agent.id] = nil
                    return "Routine desktop request expired with no person present or was denied; nothing touched the desktop."
                }
                return "\(userName) said no to looking at \(cardSubject). Do not ask again for it in this answer."
            }

            guard isDesktopGenerationCurrent(generation, mode: mode, for: agent.id) else {
                settle(card.id, of: agent.id, .denied, output: nil)
                return "The desktop session changed before reading \(app); nothing was read."
            }
            if desktopCoordinator.controller.isHandOverSuspended || desktopCoordinator.controller.takeoverEpoch != startTakeoverEpoch {
                settle(card.id, of: agent.id, .denied, output: nil)
                return "Desktop observation was invalidated by handover; nothing was read."
            }
            if usesNativeCoordinator, !nativeDesktopObserver.availability().isReady {
                settle(card.id, of: agent.id, .denied, output: nil)
                return "Native Accessibility backend became unavailable; refusing to downgrade to legacy CLI."
            }

            // If the person explicitly consented to a DIFFERENT window than the session's previous
            // bound target, rebind the session to the newly consented target now.
            if let resolvedTarget,
               let currentBound = desktopCoordinator.controller.session(sessionID)?.boundTarget,
               currentBound != resolvedTarget {
                desktopCoordinator.controller.rebindTarget(sessionID: sessionID, to: resolvedTarget)
            }

            // Step 3: Observe through the shared coordinator, pinning `preferredTarget` to the consented window.
            let stepResult = await desktopCoordinator.observe(
                sessionID: sessionID,
                app: app,
                preferredTarget: resolvedTarget,
                readConsentGranted: true
            )

            guard isDesktopGenerationCurrent(generation, mode: mode, for: agent.id) else {
                settle(card.id, of: agent.id, .denied, output: nil)
                return "The desktop session changed while reading \(app); the late observation was discarded."
            }
            if desktopCoordinator.controller.isHandOverSuspended || desktopCoordinator.controller.takeoverEpoch != startTakeoverEpoch {
                settle(card.id, of: agent.id, .denied, output: nil)
                return "Desktop observation was invalidated by handover and discarded. Look again."
            }

            switch stepResult {
            case let .blocked(outcome):
                let explanation = Self.describeDesktopOutcome(outcome, userName: userName)
                settle(card.id, of: agent.id, .denied, output: explanation)
                return explanation

            case let .value(obs):
                if let resolvedTarget, obs.target != resolvedTarget {
                    desktopCoordinator.controller.rebindTarget(sessionID: sessionID, to: resolvedTarget)
                    settle(card.id, of: agent.id, .denied, output: "Window changed while reading; discarded.")
                    return "The window in \(app) changed while reading; the observation was discarded. Ask again to read the new window."
                }
                if obs.targetIdentityVerified {
                    lookAllowedTargets[agent.id, default: []].insert(obs.target)
                    desktopSensitiveRegions.update(from: obs)
                }
                let legacyWindow = obs.legacyWindow
                looks[agent.id, default: [:]][app.lowercased()] = legacyWindow
                typedLooks[agent.id, default: [:]][app.lowercased()] = obs
                activeDesktopApps[agent.id] = app
                settle(card.id, of: agent.id, .done, output: obs.outline)
                return obs.outline.isEmpty ? "\(app) shows nothing readable." : obs.outline
            }
        }

        // Legacy `mode == nil` CLI-only path (preserves existing AgentDesktop compatibility).
        let liveSessionGranted = hasActiveLiveSafeDesktopGrant(
            for: agent.id,
            desktopGeneration: generation,
            mode: mode,
            forMutation: false,
            targetApp: app
        )
        let allowed = liveSessionGranted || lookAllowed[agent.id]?.contains(app.lowercased()) == true
        let consentDetail = DesktopConsentDetail(
            purpose: .readWindow,
            appName: app,
            scopeSummary: "Accessibility text & controls",
            durationSummary: liveSessionGranted ? "This Live session" : "This answer only"
        )
        guard let card = await showDesktopCard(
            Activity(kind: .lookAt, subject: app, reason: reason, app: app, desktopConsent: consentDetail),
            to: agent.id,
            asking: !allowed
        ) else {
            return "\(userName) said no to looking at \(app). Do not ask again for it in this answer."
        }
        guard isDesktopGenerationCurrent(generation, mode: mode, for: agent.id),
              !desktopCoordinator.controller.isHandOverSuspended,
              desktopCoordinator.controller.takeoverEpoch == startTakeoverEpoch else {
            settle(card.id, of: agent.id, .denied, output: nil)
            return "The desktop session changed or handover occurred before reading \(app); nothing was read."
        }
        do {
            let window = try await desktop.look(at: app)
            guard isDesktopGenerationCurrent(generation, mode: mode, for: agent.id),
                  !desktopCoordinator.controller.isHandOverSuspended,
                  desktopCoordinator.controller.takeoverEpoch == startTakeoverEpoch else {
                settle(card.id, of: agent.id, .denied, output: nil)
                return "The desktop session changed or handover occurred while reading \(app); the late observation was discarded."
            }
            lookAllowed[agent.id, default: []].insert(app.lowercased())
            looks[agent.id, default: [:]][app.lowercased()] = window
            activeDesktopApps[agent.id] = app
            settle(card.id, of: agent.id, .done, output: window.outline)
            return window.outline.isEmpty ? "\(app) shows nothing readable." : window.outline
        } catch {
            return failComputer(card.id, agent.id, error)
        }
    }

    // MARK: On-demand guarded window capture (Phase 5)

    private func captureWindow(
        in app: String,
        crop: DesktopRect?,
        reason: String?,
        generation: UInt64,
        mode: DesktopMode?,
        as agent: Agent
    ) async -> ToolExecutionResult {
        if desktopCoordinator.controller.isHandOverSuspended {
            return .text("Window capture is blocked while \(userName) has control of an app.")
        }
        let startTakeoverEpoch = desktopCoordinator.controller.takeoverEpoch
        let backend = selectDesktopBackend(for: agent.id, mode: mode)
        if (backend == .nativeAX || backend == .fixture), !nativeDesktopObserver.availability().isReady {
            return .text("Native Accessibility backend became unavailable; refusing to capture or downgrade.")
        }
        guard desktopCapturer.supportsCapture,
              desktopCoordinator.controller.observer.capabilities.contains(.captureWindow) else {
            return .text("Window capture is not available on this backend. Stay with Accessibility text.")
        }
        guard let config = provider(agent.providerID) else {
            return .text("This teammate has no configured provider.")
        }
        // Text-only fallback for providers that do not support vision (e.g. DeepSeek).
        guard config.seesPictures else {
            return .text("\(config.name) does not support images; stay with Accessibility text instead.")
        }
        let key = app.lowercased()
        guard let obs = typedLooks[agent.id]?[key], obs.targetIdentityVerified else {
            return .text("Look at \(app) first with look_at_app so the authorized window is verified before capturing.")
        }

        let scope: DesktopCaptureScope = if let crop {
            .windowCrop(target: obs.target, rect: crop)
        } else {
            .windowFull(target: obs.target)
        }

        // Pre-consent safety gate BEFORE formatting coordinates or showing any approval cards:
        // verifies complete AX coverage, safe in-range crop containment, and protected-control exclusion.
        if let blockedReason = DesktopVisionPolicy.validateProtectedExclusion(scope: scope, observation: obs) {
            return .text(blockedReason)
        }

        let scopeSummary: String
        if let crop {
            guard let described = DesktopVisionPolicy.describeCropScope(crop) else {
                return .text("Invalid crop arguments: coordinates exceed safe screen bounds. Refusing to expand to a full-window capture.")
            }
            scopeSummary = described
        } else {
            scopeSummary = "Full window"
        }

        let effectiveMode = coordinatorSessionMode(for: mode)
        let sessionID = ensureDesktopSession(for: agent.id, mode: effectiveMode)
        guard desktopCoordinator.controller.session(sessionID) != nil else {
            return .text("Desktop session is not active.")
        }

        // One capture means strictly ONE capture and (if remote) ONE transfer bound to this unique
        // requestID, answer generation, target window/document, exact scope, and provider configuration.
        let captureRequestID = UUID()
        defer {
            desktopCoordinator.controller.revokeCaptureGrant(sessionID: sessionID, requestID: captureRequestID)
        }

        // Consent 1: Fresh one-shot capture consent matching this exact request and scope.
        let captureDetail = DesktopConsentDetail(
            purpose: crop == nil ? .captureFullWindow : .captureCrop,
            appName: app,
            windowTitle: obs.target.window.title,
            documentIdentity: obs.target.window.documentIdentity,
            scopeSummary: scopeSummary,
            durationSummary: "One capture · transient (never saved)"
        )
        guard let captureCard = await showDesktopCard(
            Activity(
                kind: .lookAt,
                subject: captureDetail.attentionSummary,
                reason: reason ?? "Visual inspection",
                app: app,
                desktopConsent: captureDetail
            ),
            to: agent.id,
            asking: true
        ) else {
            return .text("\(userName) said no to capturing \(app).")
        }
        guard isDesktopGenerationCurrent(generation, mode: mode, for: agent.id) else {
            settle(captureCard.id, of: agent.id, .denied, output: nil)
            return .text("The desktop session changed before capture.")
        }
        guard !desktopCoordinator.controller.isHandOverSuspended,
              desktopCoordinator.controller.takeoverEpoch == startTakeoverEpoch else {
            settle(captureCard.id, of: agent.id, .denied, output: nil)
            return .text("Window capture blocked: handover occurred while waiting for consent. Look again first.")
        }
        desktopCoordinator.controller.grantCapture(
            sessionID: sessionID,
            requestID: captureRequestID,
            answerGeneration: generation,
            scope: scope
        )
        settle(captureCard.id, of: agent.id, .done, output: "Capture consent granted (\(scopeSummary)).")

        // Consent 2: Fresh one-shot remote-provider transfer consent bound to this exact requestID,
        // scope, window/document, and stable provider configuration (ID + endpoint host + name).
        let isRemote = !Self.isLocalVisionProvider(config)
        let providerHost = config.baseURL.host()?.lowercased() ?? ""
        if isRemote {
            let transferDetail = DesktopConsentDetail(
                purpose: .sendCaptureToProvider,
                appName: app,
                windowTitle: obs.target.window.title,
                documentIdentity: obs.target.window.documentIdentity,
                scopeSummary: scopeSummary,
                providerName: config.name,
                providerHost: providerHost,
                durationSummary: "One capture · transient (never saved)"
            )
            guard let transferCard = await showDesktopCard(
                Activity(
                    kind: .lookAt,
                    subject: transferDetail.attentionSummary,
                    reason: "Transient image only; never saved",
                    app: app,
                    desktopConsent: transferDetail
                ),
                to: agent.id,
                asking: true
            ) else {
                desktopCoordinator.controller.revokeCaptureGrant(sessionID: sessionID, requestID: captureRequestID)
                return .text("\(userName) said no to sending a capture of \(app) to \(config.name).")
            }
            guard isDesktopGenerationCurrent(generation, mode: mode, for: agent.id) else {
                settle(transferCard.id, of: agent.id, .denied, output: nil)
                desktopCoordinator.controller.revokeCaptureGrant(sessionID: sessionID, requestID: captureRequestID)
                return .text("The desktop session changed before remote transfer.")
            }
            guard !desktopCoordinator.controller.isHandOverSuspended,
                  desktopCoordinator.controller.takeoverEpoch == startTakeoverEpoch else {
                settle(transferCard.id, of: agent.id, .denied, output: nil)
                desktopCoordinator.controller.revokeCaptureGrant(sessionID: sessionID, requestID: captureRequestID)
                return .text("Window capture blocked: handover occurred while waiting for transfer consent. Look again first.")
            }
            desktopCoordinator.controller.grantRemoteTransfer(
                sessionID: sessionID,
                requestID: captureRequestID,
                answerGeneration: generation,
                scope: scope,
                provider: config.name,
                providerID: config.id,
                providerHost: providerHost
            )
            settle(transferCard.id, of: agent.id, .done, output: "Remote transfer granted for \(config.name) (\(providerHost)).")
        }

        // Post-consent, pre-capture fresh AX recheck: verify the target window did not change,
        // no handover occurred, AX coverage is complete, and no protected control appeared.
        if desktopCoordinator.controller.isHandOverSuspended || desktopCoordinator.controller.takeoverEpoch != startTakeoverEpoch {
            return .text("Window capture blocked: handover occurred while waiting for consent. Look again first.")
        }
        guard isDesktopGenerationCurrent(generation, mode: mode, for: agent.id) else {
            return .text("The desktop session changed before capture.")
        }
        if (backend == .nativeAX || backend == .fixture), !nativeDesktopObserver.availability().isReady {
            return .text("Native Accessibility backend became unavailable before capture; refusing to downgrade.")
        }
        let liveTarget = try? await desktopCoordinator.controller.observer.resolveTarget(app: app, preferredTarget: nil)
        guard isDesktopGenerationCurrent(generation, mode: mode, for: agent.id),
              !desktopCoordinator.controller.isHandOverSuspended,
              desktopCoordinator.controller.takeoverEpoch == startTakeoverEpoch else {
            return .text("Window capture blocked: handover or session change occurred before capture. Look again first.")
        }
        if let liveTarget, liveTarget != obs.target {
            return .text("Capture blocked: target window or document changed while waiting for consent.")
        }
        let freshStep = await desktopCoordinator.observe(
            sessionID: sessionID,
            app: app,
            preferredTarget: obs.target,
            readConsentGranted: true
        )
        guard isDesktopGenerationCurrent(generation, mode: mode, for: agent.id),
              !desktopCoordinator.controller.isHandOverSuspended,
              desktopCoordinator.controller.takeoverEpoch == startTakeoverEpoch else {
            return .text("Window capture blocked: handover occurred before capture; look again first.")
        }
        guard case let .value(freshObs) = freshStep, freshObs.target == obs.target else {
            return .text("Capture blocked: could not verify fresh Accessibility state before capturing.")
        }
        desktopSensitiveRegions.update(from: freshObs)
        typedLooks[agent.id, default: [:]][key] = freshObs
        if let blockedReason = DesktopVisionPolicy.validateProtectedExclusion(scope: scope, observation: freshObs) {
            return .text(blockedReason)
        }

        let budgets = desktopCoordinator.controller.budgets
        let request = DesktopCaptureRequest(
            requestID: captureRequestID,
            sessionID: sessionID,
            answerGeneration: generation,
            scope: scope,
            maxDimension: budgets.maxCaptureDimension,
            maxBytes: budgets.maxCaptureBytes,
            remoteProvider: isRemote ? config.name : nil,
            remoteProviderID: isRemote ? config.id : nil,
            remoteProviderHost: isRemote ? providerHost : nil,
            expectedWindowBounds: freshObs.windowBounds
        )
        let result = await desktopCoordinator.controller.capture(request)
        guard isDesktopGenerationCurrent(generation, mode: mode, for: agent.id) else {
            return .text("The desktop session changed during capture; image discarded.")
        }
        if desktopCoordinator.controller.isHandOverSuspended || desktopCoordinator.controller.takeoverEpoch != startTakeoverEpoch {
            return .text("Handover occurred during capture; image discarded. Look again and request fresh consent.")
        }
        switch result {
        case let .blocked(outcome):
            return .text(Self.describeDesktopOutcome(outcome, userName: userName))
        case let .value(capture):
            // Pre-transfer recheck: confirm provider still matches stable ID + host + name.
            guard let liveConfig = provider(agent.providerID),
                  DesktopVisionPolicy.canTransmitImage(
                      to: liveConfig,
                      mediaType: capture.mediaType,
                      consentedRemoteProvider: config.name,
                      consentedProviderID: config.id,
                      consentedProviderHost: isRemote ? providerHost : nil
                  ) else {
                return .text("Provider configuration changed before transfer; capture image was discarded.")
            }
            let image = TurnImage(mediaType: capture.mediaType, data: capture.bytes)
            return ToolExecutionResult(
                text: "Captured \(app) — \(freshObs.target.window.title) (\(scopeSummary), \(capture.width)×\(capture.height), advisory only — verify controls via Accessibility before acting).",
                transientImages: [image],
                authorizedProviderName: liveConfig.name,
                authorizedProviderID: liveConfig.id,
                authorizedProviderHost: isRemote ? providerHost : nil,
                captureTakeoverEpoch: startTakeoverEpoch
            )
        }
    }

    private static func isLocalVisionProvider(_ config: ProviderConfig) -> Bool {
        guard let host = config.baseURL.host()?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }

    /// Selects ONE desktop backend per session/answer and keeps it fixed so refs are never mixed
    /// and actions are never replayed across backends (ADR 0058).
    /// Ordinary chat (`mode == nil`) preserves legacy CLI behavior when the CLI is ready, and uses
    /// a consistent native session when only native Accessibility is available.
    func selectDesktopBackend(for agentID: UUID, mode: DesktopMode?) -> DesktopBackendKind {
        if let existing = sessionDesktopBackend[agentID] { return existing }
        let chosen: DesktopBackendKind
        if mode != nil {
            chosen = nativeDesktopObserver.availability().isReady ? nativeDesktopObserver.backendKind : desktop.backendKind
        } else if desktop.availability().isReady {
            chosen = desktop.backendKind
        } else if nativeDesktopObserver.availability().isReady {
            chosen = nativeDesktopObserver.backendKind
        } else {
            chosen = desktop.backendKind
        }
        sessionDesktopBackend[agentID] = chosen
        return chosen
    }

    // MARK: Mutations routed through shared DesktopCoordinator

    /// True ONLY when:
    /// - `Other apps` is enabled (`rest.computerUse == true`)
    /// - `agentID` owns the active Muster Live session AND explicitly enabled `allowSessionSafeDesktop`
    ///   or `allowFullLiveDrive` (active, non-kill-switched Full Live / Drive)
    /// - Live microphone is actively `.listening` (never when muted, paused, errored, or off)
    /// - The currently executing turn is OWNED by Live (`liveOwnedRunID == activeRunIDs[agentID]`)
    ///   and matches `desktopGeneration` and `session.desktopMode` (ordinary chat turns NEVER inherit Live grants!)
    /// - Neither the frontmost app nor `targetApp`/`targetBundleID` is a sensitive password/Keychain app
    /// - For mutations (`forMutation == true`), the mode actually allows mutation (never Guide/Preview/nil)
    /// - No handover has occurred since Live started (`takeoverEpoch == liveSessionTakeoverEpoch`)
    /// - This is NOT an unattended routine
    func hasActiveLiveSafeDesktopGrant(
        for agentID: UUID,
        desktopGeneration: UInt64,
        mode: DesktopMode?,
        forMutation: Bool,
        targetApp: String? = nil,
        targetBundleID: String? = nil
    ) -> Bool {
        guard rest.computerUse,
              let session = liveSession,
              session.agentID == agentID,
              session.micState == .listening,
              session.activeTaskID != nil,
              let ownedRunID = liveOwnedRunID,
              activeRunIDs[agentID] == ownedRunID,
              liveActiveDesktopGeneration == desktopGeneration,
              let sessionMode = session.desktopMode,
              mode == sessionMode,
              !desktopCoordinator.controller.isHandOverSuspended,
              desktopCoordinator.controller.takeoverEpoch == liveSessionTakeoverEpoch,
              activeRoutineRun[agentID] == nil else {
            return false
        }
        if session.pausedSensitiveAppName != nil {
            return false
        }
        if let targetApp, LiveSensitiveAppFilter.sensitiveAppName(bundleID: targetBundleID, appName: targetApp) != nil {
            return false
        }
        if session.permissions.allowFullLiveDrive && session.drivePausedByKillSwitch {
            return false
        }
        guard session.permissions.allowSessionSafeDesktop || session.isFullLiveDriveActive else {
            return false
        }
        if forMutation {
            return sessionMode.allowsMutation
        }
        return true
    }

    /// One click, typed text or key press: checked against the latest look, bound to the current
    /// desktop generation, shown as a card with Run or Deny, and the look is spent either way.
    func operate(
        _ name: String,
        in app: String,
        arguments: (ref: String?, text: String?, keys: String?, reason: String?, submit: Bool),
        generation: UInt64,
        mode: DesktopMode?,
        as agent: Agent
    ) async -> String {
        let startTakeoverEpoch = desktopCoordinator.controller.takeoverEpoch
        if desktopCoordinator.controller.isHandOverSuspended {
            return "Desktop actions are suspended while \(userName) has control of an app. Wait until they finish."
        }
        let backend = selectDesktopBackend(for: agent.id, mode: mode)
        let usesNativeCoordinator = (backend == .nativeAX) || (backend == .fixture)
        // Explicit modes (`mode != nil`) ALWAYS enforce the same typed policy boundary via
        // `DesktopCoordinator` regardless of backend (never downgrading to unguarded legacy CLI).
        // Only ordinary chat (`mode == nil`) with CLI selected preserves the legacy compatibility path.
        let usesCoordinator = usesNativeCoordinator || (mode != nil)

        if usesCoordinator {
            let effectiveMode = coordinatorSessionMode(for: mode)
            if !effectiveMode.allowsMutation {
                if mode == nil && nativeDesktopExecutor.supportedModes.isEmpty {
                    return "This session is using read-only native Accessibility observation and cannot execute actions on the legacy CLI backend."
                }
                return DesktopPolicy.modeRefusalMessage(tool: name, mode: effectiveMode)
            }
            if usesNativeCoordinator {
                guard nativeDesktopObserver.availability().isReady else {
                    return "Native Accessibility backend became unavailable; refusing to downgrade to legacy CLI or replay across backends."
                }
                if effectiveMode == .drive,
                   isFullLiveDriveAuthorizedForActiveRun(
                       agentID: agent.id,
                       scope: AnswerScope(agentID: agent.id, mode: mode, generation: generation, destination: .local)
                   ) {
                    return await operateViaFullLiveDrive(
                        name,
                        in: app,
                        arguments: arguments,
                        as: agent
                    )
                }
                if nativeDesktopExecutor.supportedModes.isEmpty {
                    return "This session is using read-only native Accessibility observation and cannot execute actions on the legacy CLI backend."
                }
                if effectiveMode == .drive, !nativeDesktopExecutor.supportedModes.contains(.drive) {
                    return "Drive mode is not supported on this backend."
                }
            } else if effectiveMode == .drive {
                if isFullLiveDriveAuthorizedForActiveRun(
                    agentID: agent.id,
                    scope: AnswerScope(agentID: agent.id, mode: mode, generation: generation, destination: .local)
                ) {
                    return await operateViaFullLiveDrive(
                        name,
                        in: app,
                        arguments: arguments,
                        as: agent
                    )
                }
                return "Drive mode is not supported on this backend."
            }
            let key = app.lowercased()
            guard let obs = typedLooks[agent.id]?[key] else {
                return "Look at \(app) first with look_at_app: steps act on the latest look, and each step uses it up."
            }
            guard obs.generation.backend == backend else {
                looks[agent.id]?[key] = nil
                typedLooks[agent.id]?[key] = nil
                return "Observation backend does not match session backend; refusing to replay across backends."
            }
            let sessionID = ensureDesktopSession(for: agent.id, mode: effectiveMode)
            if let activeSession = desktopCoordinator.controller.session(sessionID),
               activeSession.backend != backend {
                looks[agent.id]?[key] = nil
                typedLooks[agent.id]?[key] = nil
                return "Session backend changed mid-answer; refusing to downgrade or replay across backends."
            }

            let operation: DesktopOperationKind
            let subject: String
            let expectedEffect: DesktopExpectedEffect

            if name == "press_keys" {
                let keys = arguments.keys?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
                guard DesktopAction.isKeys(keys) else { return "press_keys needs keys like return or cmd+s." }
                operation = .shortcut(keys: keys)
                subject = "Press \(keys)"
                expectedEffect = DesktopExpectedEffect(kind: .unknown, summary: subject)
            } else {
                let ref = (arguments.ref ?? "").trimmingCharacters(in: CharacterSet(charactersIn: " []@"))
                guard let control = obs.control(for: ref) else {
                    return "There is no \(ref.isEmpty ? "ref" : ref) in your latest look at \(app). Use a ref from it, like [e8]."
                }
                if control.sensitivity.requiresHandOver {
                    looks[agent.id]?[key] = nil
                    typedLooks[agent.id]?[key] = nil
                    return "\(control.displayDescription) is protected. Use hand_over so \(userName) can handle it directly."
                }
                if name == "type_in_app" {
                    let text = arguments.text ?? ""
                    guard !text.isEmpty, text.count <= 2_000 else { return "type_in_app needs text, at most 2,000 characters." }
                    operation = .setValue(ref: ref, text: text)
                    if arguments.submit {
                        // AXConfirm can submit a form, send a message, or trigger navigation:
                        // separate writing from confirming as an uncertain effect that ALWAYS
                        // requires an explicit approval card naming AXConfirm and binding submit=1.
                        subject = "Type “\(text)” and submit (AXConfirm) into \(control.displayDescription)"
                        expectedEffect = DesktopExpectedEffect(
                            kind: .unknown,
                            summary: subject,
                            expectedValue: text
                        )
                    } else {
                        subject = "Type “\(text)” into \(control.displayDescription)"
                        expectedEffect = DesktopExpectedEffect(
                            kind: .localUIEdit,
                            summary: subject,
                            expectedValue: text
                        )
                    }
                } else {
                    operation = .press(ref: ref)
                    subject = "Click \(control.displayDescription)"
                    // Language-independent classification: ONLY controls with typed bounded-local
                    // AX evidence (e.g., checkbox/switch/radio/tab/disclosure/stepper/slider) are
                    // classified as `.localUIEdit`. Any untyped button/menuitem/link in any language
                    // has unverified effect and hands over unless a destination/effect is established.
                    let effectKind: DesktopEffectKind = (control.effectEvidence == .boundedLocalUI) ? .localUIEdit : .externalEffect
                    expectedEffect = DesktopExpectedEffect(kind: effectKind, summary: subject)
                }
            }

            // Spend cached look immediately: next step always requires a fresh look.
            looks[agent.id]?[key] = nil
            typedLooks[agent.id]?[key] = nil

            let request = DesktopOperationRequest(
                sessionID: sessionID,
                target: obs.target,
                generation: obs.generation,
                operation: operation,
                expectedEffect: expectedEffect,
                reason: arguments.reason,
                submit: arguments.submit
            )

            // Under an explicit Live session grant on an active, unmuted, Live-owned Background
            // turn, strictly bounded `.localUIEdit` actions (WITHOUT `submit: true`) run without
            // repeating a modal card. `submit: true` (AXConfirm), protected controls, external/
            // destructive actions, shortcuts, Guide/Preview, ordinary chat, and Drive NEVER bypass.
            let autoApproveSafeLocalEdit = !arguments.submit
                && expectedEffect.kind == .localUIEdit
                && hasActiveLiveSafeDesktopGrant(
                    for: agent.id,
                    desktopGeneration: generation,
                    mode: mode,
                    forMutation: true,
                    targetApp: app,
                    targetBundleID: obs.target.app.bundleID
                )

            var approvalCardID: UUID?
            let outcome = await desktopCoordinator.perform(request) { [weak self] req in
                guard let self else { return nil }
                guard self.isDesktopGenerationCurrent(generation, mode: mode, for: agent.id),
                      !self.desktopCoordinator.controller.isHandOverSuspended,
                      self.desktopCoordinator.controller.takeoverEpoch == startTakeoverEpoch else {
                    return nil
                }
                guard let card = await self.showDesktopCard(
                    Activity(kind: .operate, subject: subject, reason: arguments.reason, app: app),
                    to: agent.id,
                    asking: !autoApproveSafeLocalEdit
                ) else {
                    return nil
                }
                approvalCardID = card.id
                guard self.isDesktopGenerationCurrent(generation, mode: mode, for: agent.id),
                      !self.desktopCoordinator.controller.isHandOverSuspended,
                      self.desktopCoordinator.controller.takeoverEpoch == startTakeoverEpoch else {
                    self.settle(card.id, of: agent.id, .denied, output: nil)
                    return nil
                }
                if usesNativeCoordinator, !self.nativeDesktopObserver.availability().isReady {
                    self.settle(card.id, of: agent.id, .denied, output: "Native backend unavailable.")
                    return nil
                }
                return DesktopApprovalBinding.matching(
                    req,
                    approvalID: card.id,
                    agentID: agent.id,
                    approvedAt: self.clock()
                )
            }

            let summary = Self.describeDesktopOutcome(outcome, userName: userName)
            if let cardID = approvalCardID {
                switch outcome {
                case .verified:
                    settle(cardID, of: agent.id, .done, output: summary)
                case .denied, .cancelled, .handOverRequired:
                    settle(cardID, of: agent.id, .denied, output: summary)
                case .stale, .unknown, .unsupported:
                    settle(cardID, of: agent.id, .failed, output: summary)
                case .previewed:
                    settle(cardID, of: agent.id, .done, output: summary)
                }
            }
            if case .verified = outcome {
                return summary + " Look at \(app) again before the next step."
            }
            return summary
        }

        // Legacy CLI rollback / ordinary-chat path (enforces mode policy, capabilities, protected controls,
        // single-use generation binding and post-approval revalidation).
        if let mode {
            if !mode.allowsMutation {
                return DesktopPolicy.modeRefusalMessage(tool: name, mode: mode)
            }
            let availability = desktop.availability()
            guard availability.isReady else {
                return "Other apps cannot act in \(app): backend is not ready."
            }
            if mode == .drive {
                guard availability.capabilities.contains(.physicalInput) else {
                    return "Drive mode is not supported on this backend."
                }
            } else {
                guard availability.capabilities.contains(.actAX) else {
                    return "Background actions are not supported on this backend."
                }
            }
        }

        let key = app.lowercased()
        let action: DesktopAction
        let subject: String
        if name == "press_keys" {
            let keys = arguments.keys?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            guard DesktopAction.isKeys(keys) else { return "press_keys needs keys like return or cmd+s." }
            if mode != nil, looks[agent.id]?[key] == nil {
                return "Look at \(app) first with look_at_app: shortcuts require a fresh observation before running."
            }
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
            if mode != nil, Self.isProtectedControlDescription(control) {
                looks[agent.id]?[key] = nil
                return "\(control) is protected. Use hand_over so \(userName) can handle it directly."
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
        looks[agent.id]?[key] = nil
        typedLooks[agent.id]?[key] = nil

        // Parity with the native AX path: under an active, unmuted, Live-owned Background turn's
        // safe-desktop grant, non-protected `type_in_app` (WITHOUT `submit: true`) runs without
        // repeating a modal card. `submit: true`, `press_keys`, ordinary chat, and untyped clicks
        // ALWAYS require confirmation.
        let autoApproveLegacyType = (name == "type_in_app")
            && !arguments.submit
            && hasActiveLiveSafeDesktopGrant(
                for: agent.id,
                desktopGeneration: generation,
                mode: mode,
                forMutation: true,
                targetApp: app
            )
            && !Self.isProtectedControlDescription(subject)

        guard let card = await showDesktopCard(
            Activity(kind: .operate, subject: subject, reason: arguments.reason, app: app), to: agent.id, asking: !autoApproveLegacyType
        ) else {
            return "\(userName) said no. Do not try the same step again; ask them what they want instead."
        }
        guard isDesktopGenerationCurrent(generation, mode: mode, for: agent.id),
              !desktopCoordinator.controller.isHandOverSuspended,
              desktopCoordinator.controller.takeoverEpoch == startTakeoverEpoch else {
            settle(card.id, of: agent.id, .denied, output: nil)
            return "The desktop session changed or handover occurred while waiting for approval; nothing was run."
        }
        do {
            let result = try await desktop.act(action)
            guard isDesktopGenerationCurrent(generation, mode: mode, for: agent.id),
                  !desktopCoordinator.controller.isHandOverSuspended,
                  desktopCoordinator.controller.takeoverEpoch == startTakeoverEpoch else {
                settle(card.id, of: agent.id, .done, output: "Session changed or handover occurred while the step was running; it may have taken effect.")
                return "The desktop session changed or handover occurred while the step was in flight; it may have taken effect. Look at \(app) again before continuing."
            }
            settle(card.id, of: agent.id, .done, output: result)
            return result + " Look at \(app) again before the next step."
        } catch {
            return failComputer(card.id, agent.id, error)
        }
    }

    // MARK: Handover (suspends ALL sessions, clears typedLooks + overlay, requires fresh look)

    /// The person takes the app for a while. Suspends observation and capture across ALL desktop
    /// sessions, dismisses overlays, clears cached looks and requires a fresh look upon return
    /// (ADR 0025, ADR 0058).
    func handOver(_ app: String, task: String?, generation: UInt64, mode: DesktopMode?, as agent: Agent) async -> String {
        let task = task?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !task.isEmpty else { return "hand_over needs the task, in one sentence." }

        // Clear ALL cached observations, read consents, sensitive caches and live overlays across
        // EVERY teammate so nothing observed or approved before takeover can survive handover.
        func clearAllTeammateDesktopCaches() {
            activeDesktopOverlay = nil
            desktopSensitiveRegions.clear()
            looks.removeAll()
            typedLooks.removeAll()
            lookAllowed.removeAll()
            lookAllowedTargets.removeAll()
        }
        clearAllTeammateDesktopCaches()

        // Suspend observation & capture across ALL active desktop sessions in the shared coordinator,
        // bump the crew-wide takeover epoch, pause Live mic, and actively cancel any in-flight desktop work.
        let sessionID = ensureDesktopSession(for: agent.id, mode: coordinatorSessionMode(for: mode))
        desktopCoordinator.controller.beginHandOver(sessionID: sessionID, reason: task)
        pauseLiveForHandOver()
        defer {
            desktopCoordinator.controller.endHandOver(sessionID: sessionID)
            clearAllTeammateDesktopCaches()
            resumeLiveAfterHandOver()
        }

        guard let card = await showDesktopCard(
            Activity(kind: .handOver, subject: task, app: app), to: agent.id, asking: true
        ) else {
            return "\(userName) did not do it. Do not ask again; tell them what is left and stop there."
        }
        guard isDesktopGenerationCurrent(generation, mode: mode, for: agent.id) else {
            settle(card.id, of: agent.id, .denied, output: nil)
            return "The desktop session changed during handover; start fresh."
        }
        clearAllTeammateDesktopCaches()
        updateMessage(card.id, in: agent.id) { $0.activity?.status = .done }
        return "\(userName) says it's done. Look at \(app) again before you go on; never ask what they typed."
    }

    // MARK: Guide & Preview highlight (zero mutation)

    /// Highlights a control from the latest verified observation in Guide or Preview mode (zero mutation).
    func highlightControl(
        in app: String,
        ref: String?,
        caption: String?,
        proposedValue: String?,
        mode overlayMode: DesktopMode,
        generation: UInt64,
        expectedMode: DesktopMode?,
        as agent: Agent
    ) -> String {
        guard isDesktopGenerationCurrent(generation, mode: expectedMode, for: agent.id) else {
            return "The desktop session changed; cannot highlight \(app)."
        }
        if desktopCoordinator.controller.isHandOverSuspended {
            return "Desktop highlighting is suspended while \(userName) has control of an app."
        }
        let key = app.lowercased()
        let normalizedRef = (ref ?? "").trimmingCharacters(in: CharacterSet(charactersIn: " []@"))
        guard let obs = typedLooks[agent.id]?[key] else {
            guard let legacy = looks[agent.id]?[key], let desc = legacy.controls[normalizedRef] else {
                return "Look at \(app) first with look_at_app before pointing out or previewing a control."
            }
            return "\(overlayMode.displayName): \(desc) in \(app) (no screen bounds available from legacy backend; nothing changed)."
        }
        guard let control = obs.control(for: normalizedRef) else {
            return "There is no \(normalizedRef.isEmpty ? "ref" : normalizedRef) in your latest look at \(app)."
        }
        if control.sensitivity.requiresHandOver {
            return "\(control.displayDescription) is protected. Use hand_over instead."
        }
        guard let bounds = control.bounds else {
            return "\(overlayMode.displayName): \(control.displayDescription) in \(app) has no verified screen bounds; explain its location in text instead."
        }
        let text = caption?.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = (text?.isEmpty == false ? text! : control.displayDescription)
        activeDesktopApps[agent.id] = app
        activeDesktopOverlay = DesktopOverlayTarget(
            agentID: agent.id,
            mode: overlayMode,
            target: obs.target,
            generation: obs.generation,
            controlRef: control.ref,
            controlLabel: control.displayDescription,
            bounds: bounds,
            windowBounds: obs.windowBounds,
            proposedValue: overlayMode == .preview ? proposedValue : nil,
            caption: label,
            conditional: !obs.targetIdentityVerified
        )
        if overlayMode == .preview, let proposedValue, !proposedValue.isEmpty {
            return "Previewing \(control.displayDescription) → “\(proposedValue)” in \(app). Nothing was changed."
        }
        return "Pointing to \(control.displayDescription) in \(app). Nothing was changed."
    }

    func failComputer(_ cardID: UUID, _ agentID: UUID, _ error: Error) -> String {
        settle(cardID, of: agentID, .failed, output: error.localizedDescription)
        return "Failed: \(error.localizedDescription)"
    }

    static func describeDesktopOutcome(_ outcome: DesktopOutcome, userName: String) -> String {
        switch outcome {
        case let .verified(detail, _):
            detail
        case let .denied(reason):
            reason.isEmpty ? "\(userName) said no. Do not try the same step again." : reason
        case let .cancelled(reason, mayHaveCompleted):
            mayHaveCompleted
                ? "\(reason) The step may have taken effect; look again before continuing."
                : reason
        case let .stale(reason):
            "\(reason) Look again before continuing."
        case let .unknown(reason, _):
            "\(reason) Do not blindly retry; look again first."
        case let .handOverRequired(reason, _):
            "\(reason) Use hand_over so \(userName) can handle it directly."
        case let .previewed(summary, _, _):
            summary
        case let .unsupported(_, reason):
            reason
        }
    }

    private static func isProtectedControlDescription(_ description: String) -> Bool {
        let lower = description.lowercased()
        return lower.contains("securetextfield")
            || lower.contains("password")
            || lower.contains("passcode")
            || lower.contains("one-time")
            || lower.contains("otp")
            || lower.contains("captcha")
            || lower.contains("cvv")
            || lower.contains("card number")
    }
}
