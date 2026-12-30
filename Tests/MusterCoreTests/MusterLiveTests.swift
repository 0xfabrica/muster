import Foundation
@testable import MusterCore
import Testing

/// Comprehensive permanent offline regression suite for Muster Live (Spec 0005, ADR 0060).
/// Exercises real `AppModel` entry points with deterministic synthetic audio events, fake
/// app launcher, monotonic clock, and scripted/gated providers (zero network, zero real mic).
@MainActor
@Suite("Muster Live regressions", .serialized)
struct MusterLiveTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    // MARK: Deterministic Test Doubles

    /// Synthetic continuous listener that records lifecycle calls and emits audio events on demand.
    final class FakeLiveListener: LiveListening, @unchecked Sendable {
        private let lock = NSLock()
        private var _startCount = 0
        private var _stopCount = 0
        private var _isRunning = false
        private var _isMuted = false
        private var _isOutputDucked = false
        private var _shouldDeny = false
        private var _onEvent: (@Sendable (LiveAudioEvent) -> Void)?

        init(shouldDeny: Bool = false) {
            _shouldDeny = shouldDeny
        }

        var startCount: Int { lock.withLock { _startCount } }
        var stopCount: Int { lock.withLock { _stopCount } }
        var isRunning: Bool { lock.withLock { _isRunning } }
        var isMuted: Bool { lock.withLock { _isMuted } }
        var isOutputDucked: Bool { lock.withLock { _isOutputDucked } }

        func start(
            locale: Locale,
            endpointingPause: TimeInterval,
            onEvent: @escaping @Sendable (LiveAudioEvent) -> Void
        ) async throws {
            let deny = lock.withLock { () -> Bool in
                _startCount += 1
                if _shouldDeny { return true }
                _isRunning = true
                _isMuted = false
                _onEvent = onEvent
                return false
            }
            if deny { throw CallError.notAllowed("the microphone") }
        }

        func setMuted(_ muted: Bool) {
            lock.withLock { _isMuted = muted }
        }

        func setOutputDucking(_ active: Bool) {
            lock.withLock { _isOutputDucked = active }
        }

        func stop() {
            lock.withLock {
                _stopCount += 1
                _isRunning = false
            }
        }

        /// Emits an event through the last registered callback — even if `stop()` was called,
        /// allowing tests to verify that late post-close callbacks are ignored safely.
        func emit(_ event: LiveAudioEvent) {
            let handler = lock.withLock { _onEvent }
            handler?(event)
        }
    }

    /// Fake verified installed-app launcher tracking every call and current frontmost app.
    final class FakeAppLauncher: LiveAppLaunching, @unchecked Sendable {
        private let lock = NSLock()
        private var _apps: [InstalledAppRecord]
        private var _frontmost: DesktopAppInstance?
        private var _launchHistory: [String] = []
        private var _openedURLs: [(url: String, browser: String?)] = []
        private var _coldSet: Set<String>

        init(
            apps: [InstalledAppRecord] = FakeAppLauncher.defaultApps,
            frontmost: DesktopAppInstance? = DesktopAppInstance(appName: "Finder", bundleID: "com.apple.finder", processID: 100),
            coldBundleIDs: Set<String> = []
        ) {
            _apps = apps
            _frontmost = frontmost
            _coldSet = coldBundleIDs
        }

        static var defaultApps: [InstalledAppRecord] {
            [
                InstalledAppRecord(bundleID: "com.apple.Safari", displayName: "Safari", localizedNames: ["Safari"], bundleURL: URL(fileURLWithPath: "/Applications/Safari.app"), isRunning: true, processID: 4001),
                InstalledAppRecord(bundleID: "com.apple.TextEdit", displayName: "TextEdit", localizedNames: ["TextEdit"], bundleURL: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), isRunning: true, processID: 4002),
                InstalledAppRecord(bundleID: "com.apple.Notes", displayName: "Notes", localizedNames: ["Notes", "Notas"], bundleURL: URL(fileURLWithPath: "/System/Applications/Notes.app"), isRunning: false, processID: nil),
                InstalledAppRecord(bundleID: "com.apple.systempreferences", displayName: "System Settings", localizedNames: ["System Settings", "Ajustes del Sistema", "Ajustes"], bundleURL: URL(fileURLWithPath: "/System/Applications/System Settings.app"), isRunning: false, processID: nil),
                InstalledAppRecord(bundleID: "com.apple.Preview", displayName: "Preview", localizedNames: ["Preview", "Vista Previa"], bundleURL: URL(fileURLWithPath: "/System/Applications/Preview.app"), isRunning: false, processID: nil),
            ]
        }

        var launchHistory: [String] { lock.withLock { _launchHistory } }
        var openedURLs: [(url: String, browser: String?)] { lock.withLock { _openedURLs } }

        func installedApps() -> [InstalledAppRecord] {
            lock.withLock { _apps }
        }

        func frontmostApp() -> DesktopAppInstance? {
            lock.withLock { _frontmost }
        }

        func setFrontmost(_ app: DesktopAppInstance?) {
            lock.withLock { _frontmost = app }
        }

        func openOrFocus(query: String, confirmTimeout: TimeInterval) async -> LiveAppLaunchOutcome {
            let apps = installedApps()
            let match = InstalledAppCatalog.resolve(query: query, in: apps)
            switch match {
            case .notFound:
                return .notFound(query: query)
            case let .ambiguous(candidates):
                return .ambiguous(query: query, candidates: candidates)
            case let .unique(app):
                let wasCold = lock.withLock { () -> Bool in
                    _launchHistory.append(app.bundleID)
                    _frontmost = DesktopAppInstance(
                        appName: app.displayName,
                        bundleID: app.bundleID,
                        processID: app.processID ?? 5000
                    )
                    return _coldSet.remove(app.bundleID) != nil
                }
                return .opened(
                    app: app,
                    coldStart: wasCold,
                    confirmedFrontmost: true,
                    dispatchMs: wasCold ? 85 : 8,
                    confirmMs: wasCold ? 210 : 14
                )
            }
        }

        func openURL(_ url: URL, browserQuery: String?, confirmTimeout: TimeInterval) async -> LiveAppLaunchOutcome {
            let apps = installedApps()
            let targetBrowser: InstalledAppRecord
            if let browserQuery {
                switch InstalledAppCatalog.resolve(query: browserQuery, in: apps) {
                case .notFound: return .notFound(query: browserQuery)
                case let .ambiguous(c): return .ambiguous(query: browserQuery, candidates: c)
                case let .unique(app): targetBrowser = app
                }
            } else {
                targetBrowser = apps[0]
            }
            lock.withLock {
                _openedURLs.append((url.absoluteString, browserQuery))
                _frontmost = DesktopAppInstance(
                    appName: targetBrowser.displayName,
                    bundleID: targetBrowser.bundleID,
                    processID: targetBrowser.processID ?? 5000
                )
            }
            return .opened(app: targetBrowser, coldStart: false, confirmedFrontmost: true, dispatchMs: 6, confirmMs: 11)
        }
    }

    /// Provider that supports both instant scripted replies and gated slow replies that stay open
    /// until cancelled or released, letting tests interrupt in-flight turns deterministically.
    final class GatedLiveProvider: ChatProvider, @unchecked Sendable {
        enum Mode: Sendable {
            case instant(String)
            case slowThen(String)
            case toolCall(name: String, arguments: String)
        }

        private let lock = NSLock()
        private var _modes: [Mode]
        private var _receivedTurns: [[ChatTurn]] = []
        private var _cancelledStreams = 0
        private var _activeStreams = 0

        init(_ modes: [Mode]) {
            _modes = modes
        }

        var callCount: Int { lock.withLock { _receivedTurns.count } }
        var receivedTurns: [[ChatTurn]] { lock.withLock { _receivedTurns } }
        var cancelledStreams: Int { lock.withLock { _cancelledStreams } }
        var activeStreams: Int { lock.withLock { _activeStreams } }

        func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
            let mode: Mode = lock.withLock {
                _receivedTurns.append(turns)
                _activeStreams += 1
                return _modes.isEmpty ? .instant("Done.") : _modes.removeFirst()
            }
            return AsyncThrowingStream { continuation in
                switch mode {
                case let .instant(reply):
                    continuation.yield(.text(reply))
                    lock.withLock { _activeStreams = max(0, _activeStreams - 1) }
                    continuation.finish()
                case let .toolCall(name, arguments):
                    continuation.yield(.toolCall(ToolCall(id: "tc-\(UUID().uuidString)", name: name, arguments: arguments)))
                    lock.withLock { _activeStreams = max(0, _activeStreams - 1) }
                    continuation.finish()
                case let .slowThen(partial):
                    continuation.yield(.text(partial))
                    let waiter = Task {
                        // Until someone cancels it: at 15 seconds it ended by itself on a slow
                        // machine, in the middle of a test that checks it goes on.
                        try? await Task.sleep(for: .seconds(600))
                        self.lock.withLock { self._activeStreams = max(0, self._activeStreams - 1) }
                        continuation.finish()
                    }
                    continuation.onTermination = { _ in
                        waiter.cancel()
                        self.lock.withLock {
                            self._cancelledStreams += 1
                            self._activeStreams = max(0, self._activeStreams - 1)
                        }
                    }
                }
            }
        }
    }

    // Uses `DeterministicDesktopFixture` (defined in `OtherAppsIntegrationTests.swift`) for
    // verifying Live approval cards & zero unauthorized observations.

    // MARK: 1. Full 10-step continuous Spanish hands-free flow

    @Test func fullContinuousSpanishHandsFreeSession() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let listener = FakeLiveListener()
        let launcher = FakeAppLauncher(frontmost: DesktopAppInstance(appName: "Notes", bundleID: "com.apple.Notes", processID: 4003))
        let provider = GatedLiveProvider([
            .instant("La barra de direcciones está arriba en Safari."),
            .slowThen("Buscando hoteles en Madrid…"),
            .instant("Aquí tienes opciones de hoteles en Barcelona."),
            .slowThen("Buscando vuelos a Roma…"),
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider }
        )
        model.setComputerUse(true)
        model.makeLiveListener = { listener }
        model.liveAppLauncher = launcher
        let leadID = try #require(model.agents.first?.id)

        // Start Live ONCE — zero button presses after this point.
        model.startLive(for: leadID, desktopMode: .guide, permissions: LivePermissions(allowLocalAppLaunch: true))
        await eventually { model.liveSession?.micState == .listening }
        #expect(listener.startCount == 1)
        #expect(model.microphoneOwner == .live(sessionID: model.liveSession!.id, agentID: leadID))

        var seg: UInt64 = 1
        func speak(_ text: String) {
            let now = DispatchTime.now().uptimeNanoseconds
            listener.emit(.final(segmentID: seg, text: text, speechEndNanos: now, transcribedNanos: now + 5_000_000))
            seg += 1
        }

        // 1. "Abre Safari" -> instant local launch, 0 LLM calls.
        speak("Abre Safari")
        await eventually { launcher.launchHistory == ["com.apple.Safari"] && model.liveSession?.activeAppName == "Safari" }
        #expect(provider.callCount == 0)
        #expect(model.liveSession?.activeAppName == "Safari")

        // 2. "Ahora abre TextEdit" -> instant local launch, 0 LLM calls.
        speak("Ahora abre TextEdit")
        await eventually { launcher.launchHistory == ["com.apple.Safari", "com.apple.TextEdit"] && model.liveSession?.activeAppName == "TextEdit" }
        #expect(provider.callCount == 0)
        #expect(model.liveSession?.activeAppName == "TextEdit")

        // 3. "Vuelve a Safari" -> instant local switch back to Safari, 0 LLM calls.
        speak("Vuelve a Safari")
        await eventually { launcher.launchHistory == ["com.apple.Safari", "com.apple.TextEdit", "com.apple.Safari"] && model.liveSession?.activeAppName == "Safari" }
        #expect(provider.callCount == 0)
        #expect(model.liveSession?.activeAppName == "Safari")

        // 4. "Señálame la barra de direcciones" -> goes to brain with LIVE frontmost app (Safari, NOT initial Notes!).
        speak("Señálame la barra de direcciones")
        await eventually { provider.callCount == 1 && model.liveSession?.workState == .idle }
        try #require(provider.receivedTurns.count >= 1)
        let firstPrompt = provider.receivedTurns[0].compactMap(\.content).joined(separator: "\n")
        #expect(firstPrompt.contains("Safari"))
        #expect(firstPrompt.contains("barra de direcciones"))
        // Visible user chat bubble stays clean — internal Live context stays hidden in ChatMessage.context.
        let latestUserBubble = try #require(model.messages(for: leadID).last(where: { $0.role == .user }))
        #expect(latestUserBubble.content == "Señálame la barra de direcciones")
        #expect(!latestUserBubble.content.contains("[Target app:"))
        #expect(!latestUserBubble.content.contains("[Current frontmost app:"))

        // 5. "Busca hoteles en Madrid" -> starts slow streaming turn.
        speak("Busca hoteles en Madrid")
        await eventually { provider.callCount == 2 && model.liveSession?.workState.isBusy == true }

        // 6. Mid-flight voice correction: "mejor en Barcelona" -> supersedes old turn, preserves context, completes.
        speak("mejor en Barcelona")
        await eventually { provider.callCount == 3 && model.liveSession?.workState == .idle }
        #expect(provider.cancelledStreams >= 1)
        try #require(provider.receivedTurns.count >= 3)
        let correctionPrompt = provider.receivedTurns[2].compactMap(\.content).joined(separator: "\n")
        #expect(correctionPrompt.contains("Madrid"))
        #expect(correctionPrompt.contains("Barcelona"))

        // 7. Start another slow turn, then interrupt with fast partial "Para" while keeping Live listening.
        speak("Busca vuelos a Roma")
        await eventually { provider.callCount == 4 && model.liveSession?.workState.isBusy == true }
        listener.emit(.partial(segmentID: seg, text: "Para", monotonicNanos: DispatchTime.now().uptimeNanoseconds))
        seg += 1
        await eventually { model.liveSession?.workState == .interrupted(summary: "Stopped by voice") && !model.isStreaming(leadID) }
        #expect(model.liveSession?.micState == .listening)
        #expect(listener.isRunning)

        // 8. "Abre Safari" works again right after interruption (still 0 extra LLM calls).
        speak("Abre Safari")
        await eventually { launcher.launchHistory.count == 4 }
        #expect(provider.callCount == 4)

        // 9. "Deja de escuchar" closes Live immediately, stops mic, and ignores late callbacks.
        speak("Deja de escuchar")
        await eventually { model.liveSession == nil }
        #expect(listener.stopCount == 1)
        #expect(!listener.isRunning)
        #expect(model.microphoneOwner == .none)

        // Late callback after close MUST be ignored completely.
        speak("Abre TextEdit")
        try? await Task.sleep(for: .milliseconds(40))
        #expect(launcher.launchHistory.count == 4)
        #expect(provider.callCount == 4)
    }

    // MARK: 2. Segmenter: consecutive identical commands vs duplicate dedup & renewal

    @Test func segmenterConsecutiveIdenticalDedupRenewalAndEchoGate() {
        var seg = LiveSpeechSegmenter()

        // Same segment emitting final twice -> second is deduplicated by shouldAcceptFinal.
        let accept1 = seg.shouldAcceptFinal(segmentID: 1)
        let accept1Dup = seg.shouldAcceptFinal(segmentID: 1)
        // Deliberate consecutive identical command in a NEW segment -> MUST dispatch.
        let accept2 = seg.shouldAcceptFinal(segmentID: 2)
        #expect(accept1)
        #expect(!accept1Dup)
        #expect(accept2)

        // Fast endpointing commits partial after pause and advances segmentID so a repeat command works.
        var s2 = LiveSpeechSegmenter()
        let p1 = s2.ingestRecognizerTranscript(fullText: "Abre Safari", isFinal: false, nowNanos: 1_000_000_000)
        #expect(p1.count == 1)
        let f1 = s2.checkEndpointing(nowNanos: 1_500_000_000, pauseSeconds: 0.40, currentFullTextLength: "Abre Safari".count)
        guard case let .final(seg1, text1, _, _) = f1 else {
            Issue.record("Expected endpointing final event")
            return
        }
        #expect(text1 == "Abre Safari")

        // Recognizer renewal flushes seamlessly without dropping the next utterance.
        _ = s2.prepareForRecognizerRenewal(nowNanos: 2_000_000_000)
        let f2 = s2.ingestRecognizerTranscript(fullText: "Abre Safari", isFinal: true, nowNanos: 2_200_000_000)
        guard case let .final(seg2, text2, _, _) = f2.first else {
            Issue.record("Expected second identical command after renewal to dispatch")
            return
        }
        #expect(text2 == "Abre Safari")
        #expect(seg2 > seg1)

        // Self-speech echo guard rejects Muster's own spoken reply while allowing real user speech.
        s2.activeSpokenEchoText = "Opened Safari"
        #expect(s2.ingestRecognizerTranscript(fullText: "Opened Safari", isFinal: false, nowNanos: 3_000_000_000).isEmpty)
        let userInterrupt = s2.ingestRecognizerTranscript(fullText: "Para", isFinal: false, nowNanos: 3_100_000_000)
        #expect(userInterrupt.count == 1)

        // Adaptive endpointing + punctuation-rewrite dedup (real Apple SFSpeechRecognizer behavior):
        // Conversational sentences do NOT chop on a short 0.55 s breathing pause, and retroactive
        // punctuation rewrites ("Welcome. es" -> "Welcome.es") on isFinal NEVER re-emit a duplicate.
        var s3 = LiveSpeechSegmenter()
        _ = s3.ingestRecognizerTranscript(fullText: "Hola quiero que te metas", isFinal: false, nowNanos: 1_000_000_000)
        #expect(s3.checkEndpointing(nowNanos: 1_550_000_000, pauseSeconds: 0.45, currentFullText: "Hola quiero que te metas") == nil)
        _ = s3.ingestRecognizerTranscript(fullText: "Hola quiero que te metas a Welcome. es desde Google Chrome", isFinal: false, nowNanos: 1_700_000_000)
        let committed = s3.checkEndpointing(
            nowNanos: 3_150_000_000,
            pauseSeconds: 0.45,
            currentFullText: "Hola quiero que te metas a Welcome. es desde Google Chrome"
        )
        guard case let .final(_, committedText, _, _) = committed else {
            Issue.record("Expected full conversational sentence to commit after 1.35 s pause")
            return
        }
        #expect(committedText == "Hola quiero que te metas a Welcome. es desde Google Chrome")
        let retroactiveFinal = s3.ingestRecognizerTranscript(
            fullText: "Hola quiero que te metas a Welcome.es desde Google Chrome",
            isFinal: true,
            nowNanos: 3_300_000_000
        )
        #expect(retroactiveFinal.isEmpty)
    }

    // MARK: 3. Parser safety, Spanish/English localization, partial discipline, ambiguity

    @Test func parserSafetyLocalizationPartialDisciplineAndAmbiguity() {
        // Safe Spanish & English launches / switches
        #expect(LiveCommandParser.parseFinal("Abre Safari", hasActiveTask: false) == .openOrFocusApp(query: "safari", isSwitch: false))
        #expect(LiveCommandParser.parseFinal("Ahora abre TextEdit", hasActiveTask: false) == .openOrFocusApp(query: "textedit", isSwitch: false))
        #expect(LiveCommandParser.parseFinal("Vuelve a Safari", hasActiveTask: false) == .openOrFocusApp(query: "safari", isSwitch: true))
        #expect(LiveCommandParser.parseFinal("Switch to Calendar", hasActiveTask: false) == .openOrFocusApp(query: "calendar", isSwitch: true))
        #expect(LiveCommandParser.parseFinal("Open Notes", hasActiveTask: false) == .openOrFocusApp(query: "notes", isSwitch: false))
        #expect(LiveCommandParser.parseFinal("Métete a Google Chrome", hasActiveTask: false) == .openOrFocusApp(query: "google chrome", isSwitch: true))
        #expect(LiveCommandParser.parseFinal("Entra en Safari", hasActiveTask: false) == .openOrFocusApp(query: "safari", isSwitch: true))
        #expect(LiveCommandParser.parseFinal("Bueno abre Claude", hasActiveTask: false) == .openOrFocusApp(query: "claude", isSwitch: false))
        #expect(LiveCommandParser.parseFinal("Métete en mi mail", hasActiveTask: false) == .openOrFocusApp(query: "mail", isSwitch: true))
        #expect(LiveCommandParser.parseFinal("Abre mi correo", hasActiveTask: false) == .openOrFocusApp(query: "correo", isSwitch: false))
        #expect(LiveCommandParser.parseFinal("Abre mis notas", hasActiveTask: false) == .openOrFocusApp(query: "notas", isSwitch: false))
        #expect(LiveCommandParser.parseFinal("Open my Mail", hasActiveTask: false) == .openOrFocusApp(query: "mail", isSwitch: false))
        #expect(LiveCommandParser.parseFinal("Abre la app de Mail", hasActiveTask: false) == .openOrFocusApp(query: "mail", isSwitch: false))
        #expect(LiveCommandParser.parseFinal("Abre la aplicación de Notas", hasActiveTask: false) == .openOrFocusApp(query: "notas", isSwitch: false))
        #expect(LiveCommandParser.parseFinal("Abre la app Mail", hasActiveTask: false) == .openOrFocusApp(query: "mail", isSwitch: false))
        #expect(LiveCommandParser.parseFinal("Métete en la app de Mail", hasActiveTask: false) == .openOrFocusApp(query: "mail", isSwitch: true))
        // Legitimate app names starting with "App" or containing "de" MUST remain intact.
        #expect(LiveCommandParser.parseFinal("Abre App Store", hasActiveTask: false) == .openOrFocusApp(query: "app store", isSwitch: false))
        #expect(LiveCommandParser.parseFinal("Abre la App Store", hasActiveTask: false) == .openOrFocusApp(query: "app store", isSwitch: false))
        #expect(LiveCommandParser.parseFinal("Open App Store", hasActiveTask: false) == .openOrFocusApp(query: "app store", isSwitch: false))
        #expect(LiveCommandParser.parseFinal("Abre Monitor de Actividad", hasActiveTask: false) == .openOrFocusApp(query: "monitor de actividad", isSwitch: false))
        #expect(LiveCommandParser.parseFinal("Vale abre example.org en Safari", hasActiveTask: false) == .openURL(urlString: "https://example.org", browserQuery: "safari"))

        // Negations MUST NOT launch apps
        if case .openOrFocusApp = LiveCommandParser.parseFinal("No abras Safari", hasActiveTask: false) {
            Issue.record("Negation in Spanish must never trigger openOrFocusApp")
        }
        if case .openOrFocusApp = LiveCommandParser.parseFinal("Don't open Safari", hasActiveTask: false) {
            Issue.record("Negation in English must never trigger openOrFocusApp")
        }

        // Quotes / reported speech MUST NOT launch apps
        if case .openOrFocusApp = LiveCommandParser.parseFinal(#"Dijo "abre Safari""#, hasActiveTask: false) {
            Issue.record("Quoted speech must never trigger openOrFocusApp")
        }
        if case .openOrFocusApp = LiveCommandParser.parseFinal("He said 'open Safari'", hasActiveTask: false) {
            Issue.record("Reported English speech must never trigger openOrFocusApp")
        }

        // URLs, domains, paths, shell operators MUST NOT launch apps
        for dangerous in [
            "Abre https://example.com",
            "Open example.com",
            "Abre /Applications/Safari.app",
            "Open Safari && rm -rf /",
        ] {
            if case .openOrFocusApp = LiveCommandParser.parseFinal(dangerous, hasActiveTask: false) {
                Issue.record("Dangerous target must never trigger openOrFocusApp: \(dangerous)")
            }
        }

        // Incomplete fragments MUST be ignored rather than guessed
        #expect(LiveCommandParser.parseFinal("Abre", hasActiveTask: false) == .ignored)
        #expect(LiveCommandParser.parseFinal("Open", hasActiveTask: false) == .ignored)
        #expect(LiveCommandParser.parseFinal("Abre Safari y", hasActiveTask: false) == .ignored)
        #expect(LiveCommandParser.parseFinal("Abre la app", hasActiveTask: false) == .ignored)
        #expect(LiveCommandParser.parseFinal("Abre la aplicación", hasActiveTask: false) == .ignored)

        // Compound multi-action task routes to teammate instruction (not bare local launch)
        #expect(LiveCommandParser.parseFinal("Abre Safari y busca hoteles en Madrid", hasActiveTask: false) == .teammateInstruction(text: "Abre Safari y busca hoteles en Madrid", isCorrection: false))

        // Partial text NEVER launches apps — only safe instant stop/close
        #expect(LiveCommandParser.parsePartial("Abre Saf") == .none)
        #expect(LiveCommandParser.parsePartial("Abre Safari") == .none)
        #expect(LiveCommandParser.parsePartial("Para") == .stopTask)
        #expect(LiveCommandParser.parsePartial("Stop") == .stopTask)
        #expect(LiveCommandParser.parsePartial("Deja de escuchar") == .closeLive)
        #expect(LiveCommandParser.parsePartial("Cierra Live") == .closeLive)

        // Localized Spanish catalog resolution
        let apps = FakeAppLauncher.defaultApps
        if case let .unique(settings) = InstalledAppCatalog.resolve(query: "Ajustes", in: apps) {
            #expect(settings.bundleID == "com.apple.systempreferences")
        } else {
            Issue.record("Expected 'Ajustes' to resolve to System Settings")
        }
        if case let .unique(notes) = InstalledAppCatalog.resolve(query: "Notas", in: apps) {
            #expect(notes.bundleID == "com.apple.Notes")
        } else {
            Issue.record("Expected 'Notas' to resolve to Notes")
        }
        if case let .unique(preview) = InstalledAppCatalog.resolve(query: "Vista Previa", in: apps) {
            #expect(preview.bundleID == "com.apple.Preview")
        } else {
            Issue.record("Expected 'Vista Previa' to resolve to Preview")
        }

        // Ambiguous app names MUST fail closed and ask rather than guessing
        let ambiguousApps = [
            InstalledAppRecord(bundleID: "com.microsoft.VSCode", displayName: "Visual Studio Code", localizedNames: ["Visual Studio Code"], bundleURL: URL(fileURLWithPath: "/Applications/Visual Studio Code.app"), isRunning: false, processID: nil),
            InstalledAppRecord(bundleID: "com.krill.CodeRunner", displayName: "CodeRunner", localizedNames: ["CodeRunner"], bundleURL: URL(fileURLWithPath: "/Applications/CodeRunner.app"), isRunning: false, processID: nil),
        ]
        if case let .ambiguous(candidates) = InstalledAppCatalog.resolve(query: "Code", in: ambiguousApps) {
            #expect(candidates.count == 2)
        } else {
            Issue.record("Expected ambiguous query 'Code' to ask instead of guessing")
        }
    }

    // MARK: 4. Zero network on local launch, bounded opt-in enforcement, Drive stays disabled

    @Test func localAppLaunchOptInZeroNetworkAndDriveRemainsDisabled() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let listener = FakeLiveListener()
        let launcher = FakeAppLauncher()
        // Using default Offline.Provider: ANY network/LLM call will immediately fail this test!
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        model.setComputerUse(true)
        model.makeLiveListener = { listener }
        model.liveAppLauncher = launcher
        let leadID = try #require(model.agents.first?.id)

        // Drive remains disabled by default even when Live starts.
        #expect(!DrivePreconditions().experimentalEnabled)
        #expect(DrivePreconditions().firstMissingRequirement != nil)

        // 1. With local app launch opt-in DISABLED, "Abre Safari" MUST NOT launch Safari.
        model.startLive(for: leadID, desktopMode: .guide, permissions: LivePermissions(allowLocalAppLaunch: false))
        await eventually { model.liveSession?.micState == .listening }
        model.submitLiveUtterance("Abre Safari")
        try? await Task.sleep(for: .milliseconds(30))
        #expect(launcher.launchHistory.isEmpty)
        if case .failed = model.liveSession?.workState {} else {
            Issue.record("Expected local launch refusal when allowLocalAppLaunch is false")
        }

        // 2. With opt-in ENABLED, "Abre Safari" succeeds locally with 0 provider calls.
        model.startLive(for: leadID, desktopMode: .guide, permissions: LivePermissions(allowLocalAppLaunch: true))
        await eventually { model.liveSession?.micState == .listening }
        model.submitLiveUtterance("Abre Safari")
        await eventually { launcher.launchHistory == ["com.apple.Safari"] }
        #expect(model.liveSession?.desktopMode == .guide)
        #expect(DrivePreconditions().firstMissingRequirement != nil)
    }

    // MARK: 5. Voice NEVER approves pending cards; "Para" denies pending card safely

    @Test func voiceNeverApprovesCardAndParaDeniesPendingApproval() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let listener = FakeLiveListener()
        let launcher = FakeAppLauncher(frontmost: DesktopAppInstance(appName: "Notes", bundleID: "com.apple.Notes", processID: 4003))
        let fixture = DeterministicDesktopFixture()
        let missingCLI = FakeDesktop()
        missingCLI.installed = false
        let provider = GatedLiveProvider([
            .toolCall(name: "look_at_app", arguments: #"{"app":"Notes","reason":"Check meeting notes"}"#),
            .instant("Cancelled."),
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: missingCLI,
            nativeDesktopObserver: fixture
        ).offeringEveryTool()
        model.setComputerUse(true)
        model.makeLiveListener = { listener }
        model.liveAppLauncher = launcher
        let leadID = try #require(model.agents.first?.id)

        model.startLive(for: leadID, desktopMode: .guide, permissions: LivePermissions(allowLocalAppLaunch: true))
        await eventually { model.liveSession?.micState == .listening }

        model.submitLiveUtterance("Señálame el botón de guardar")
        await eventually { model.pendingApproval(of: leadID) != nil }
        let pending = try #require(model.pendingApproval(of: leadID))
        #expect(fixture.observations.isEmpty)

        // Saying verbal approvals MUST NEVER approve the card or trigger an observe.
        for phrase in ["sí", "acepta", "allow", "approve", "yes"] {
            model.submitLiveUtterance(phrase)
        }
        try? await Task.sleep(for: .milliseconds(40))
        #expect(model.pendingApproval(of: leadID)?.id == pending.id)
        #expect(fixture.observations.isEmpty)

        // Saying "Para" denies the pending card immediately and keeps Live listening.
        model.submitLiveUtterance("Para")
        await eventually { model.pendingApproval(of: leadID) == nil && model.liveSession?.workState == .interrupted(summary: "Stopped by voice") }
        #expect(fixture.observations.isEmpty)
        #expect(model.liveSession?.micState == .listening)
        #expect(listener.isRunning)
    }

    // MARK: 6. Lifecycle fail-closed: sleep/lock, double-Esc, hidden UI, teammate isolation

    @Test func lifecycleFailClosedAndTeammateIsolation() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let listener = FakeLiveListener()
        let slowProviderA = GatedLiveProvider([.slowThen("Working on A…")])
        let bProvider = GatedLiveProvider([.slowThen("Teammate B working…")])
        let isolatedModel = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in
                bProvider.callCount == 0 ? bProvider : slowProviderA
            }
        )
        let leadID = try #require(isolatedModel.agents.first?.id)
        let teammateBID = isolatedModel.addAgent().id
        isolatedModel.setComputerUse(true)
        isolatedModel.makeLiveListener = { listener }
        isolatedModel.liveAppLauncher = FakeAppLauncher()

        isolatedModel.send("Background task on B", to: teammateBID)
        await eventually { isolatedModel.isStreaming(teammateBID) }

        isolatedModel.startLive(for: leadID, desktopMode: .guide, permissions: LivePermissions())
        await eventually { isolatedModel.liveSession?.micState == .listening }
        isolatedModel.submitLiveUtterance("Busca hoteles en Madrid")
        await eventually { isolatedModel.liveSession?.workState.isBusy == true }

        // Interrupting Live on Lead MUST NOT cancel Teammate B!
        isolatedModel.stopLiveTask(reason: "Para")
        await eventually { isolatedModel.liveSession?.workState == .interrupted(summary: "Para") }
        #expect(isolatedModel.isStreaming(teammateBID))

        // Closing Live on Lead MUST NOT cancel Teammate B!
        isolatedModel.stopLive(reason: "Closed")
        #expect(isolatedModel.liveSession == nil)
        #expect(isolatedModel.microphoneOwner == .none)
        #expect(isolatedModel.isStreaming(teammateBID))

        // Sleep/lock stops Live immediately and does not auto-restart.
        let listener2 = FakeLiveListener()
        isolatedModel.makeLiveListener = { listener2 }
        isolatedModel.startLive(for: leadID, desktopMode: .guide, permissions: LivePermissions())
        await eventually { isolatedModel.liveSession?.micState == .listening }
        isolatedModel.handleSystemSleepOrLock(reason: "Mac went to sleep")
        #expect(isolatedModel.liveSession == nil)
        #expect(!listener2.isRunning)
        #expect(isolatedModel.microphoneOwner == .none)

        // Double-Escape emergency stop closes Live immediately.
        let listener3 = FakeLiveListener()
        isolatedModel.makeLiveListener = { listener3 }
        isolatedModel.startLive(for: leadID, desktopMode: .guide, permissions: LivePermissions())
        await eventually { isolatedModel.liveSession?.micState == .listening }
        isolatedModel.emergencyStopDesktopSessions()
        #expect(isolatedModel.liveSession == nil)
        #expect(!listener3.isRunning)

        // Hiding Live control surface closes Live immediately (zero invisible recording).
        let listener4 = FakeLiveListener()
        isolatedModel.makeLiveListener = { listener4 }
        isolatedModel.startLive(for: leadID, desktopMode: .guide, permissions: LivePermissions())
        await eventually { isolatedModel.liveSession?.micState == .listening }
        isolatedModel.setLiveControlVisible(false)
        #expect(isolatedModel.liveSession == nil)
        #expect(!listener4.isRunning)

        // Clean up Teammate B stream before exiting test.
        isolatedModel.stop(teammateBID)
    }

    // MARK: 7. Handover pause/resume & Single Microphone Owner arbitration

    @Test func handOverPauseResumeAndSingleMicrophoneOwner() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let listener = FakeLiveListener()
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        model.setComputerUse(true)
        model.makeLiveListener = { listener }
        model.liveAppLauncher = FakeAppLauncher()
        let leadID = try #require(model.agents.first?.id)

        model.startLive(for: leadID, desktopMode: .guide, permissions: LivePermissions())
        await eventually { model.liveSession?.micState == .listening }

        // Handover pauses Live mic without losing the session, and resumes cleanly afterwards.
        model.pauseLiveForHandOver()
        #expect(model.liveSession?.micState == .pausedForHandOver)
        #expect(listener.isMuted)
        model.resumeLiveAfterHandOver()
        #expect(model.liveSession?.micState == .listening)
        #expect(!listener.isMuted)

        // Permission denial leaves Live cleanly in permissionDenied state with mic released.
        let deniedListener = FakeLiveListener(shouldDeny: true)
        model.makeLiveListener = { deniedListener }
        model.startLive(for: leadID, desktopMode: .guide, permissions: LivePermissions())
        await eventually {
            if case .permissionDenied = model.liveSession?.micState { return true }
            return false
        }
        #expect(model.microphoneOwner == .none)

        // Single microphone owner: Push-to-Talk pauses Live mic while recording, restores on cancel.
        let listener2 = FakeLiveListener()
        model.makeLiveListener = { listener2 }
        model.startLive(for: leadID, desktopMode: .guide, permissions: LivePermissions())
        await eventually { model.liveSession?.micState == .listening }
        final class SlowPTTListener: CallListening, @unchecked Sendable {
            func listen(level: @escaping @Sendable (Double) -> Void) async throws -> String? {
                try await Task.sleep(for: .seconds(5))
                return nil
            }
            func stop() {}
        }
        model.makeListener = { SlowPTTListener() }
        model.beginPushToTalk(for: leadID, intendedApp: nil, mode: .guide)
        #expect(model.microphoneOwner == .pushToTalk(agentID: leadID))
        #expect(listener2.isMuted)
        model.cancelPushToTalk()
        #expect(model.microphoneOwner == .live(sessionID: model.liveSession!.id, agentID: leadID))
        #expect(!listener2.isMuted)
        model.stopLive()
    }

    // MARK: 8. Zero persistence of audio, partial captions, or secrets

    @Test func liveSessionNeverPersistsAudioPartialsOrSecrets() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let listener = FakeLiveListener()
        let launcher = FakeAppLauncher()
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        model.setComputerUse(true)
        model.makeLiveListener = { listener }
        model.liveAppLauncher = launcher
        let leadID = try #require(model.agents.first?.id)

        model.startLive(for: leadID, desktopMode: .guide, permissions: LivePermissions())
        await eventually { model.liveSession?.micState == .listening }

        // Emit a sensitive partial caption that never gets finalized.
        let secretPartial = "test partial caption"
        listener.emit(.partial(segmentID: 42, text: secretPartial, monotonicNanos: DispatchTime.now().uptimeNanoseconds))
        await eventually { model.liveSession?.partialTranscript == secretPartial }

        model.save()
        model.flushSave()
        let rawState = try String(contentsOf: directory.appendingPathComponent("state.json"), encoding: .utf8)
        #expect(!rawState.contains(secretPartial))
        #expect(!rawState.contains("liveSession"))
        #expect(!rawState.contains("liveLatencyTracker"))
        model.stopLive()
    }

    // MARK: 9. Honest Realtime capability evaluation

    @Test func realtimeCapabilityIsHonestAcrossProvidersAndCredentials() {
        let openAI = ProviderConfig(
            name: "OpenAI",
            baseURL: URL(string: "https://api.openai.com/v1")!,
            defaultModel: "gpt-4o"
        )
        let anthropic = ProviderConfig(
            name: "Anthropic",
            baseURL: URL(string: "https://api.anthropic.com/v1")!,
            defaultModel: "claude-sonnet-4-5"
        )
        let chatGPTPlan = ProviderConfig(
            id: ChatGPTPlan.providerID,
            name: "ChatGPT",
            baseURL: URL(string: "https://chatgpt.com/backend-api")!,
            defaultModel: "gpt-4o",
            requiresKey: false
        )
        let localCLI = ProviderConfig(
            id: LocalBrain.codex.providerID,
            name: "Codex",
            baseURL: URL(string: "http://127.0.0.1")!,
            defaultModel: "o3",
            requiresKey: false
        )

        let gemini = ProviderConfig(
            name: "Gemini",
            baseURL: URL(string: "https://generativelanguage.googleapis.com/v1beta/openai")!,
            defaultModel: "gemini-2.5-flash"
        )

        // OpenAI + API key -> supported (.openAIRealtime, audio only)
        if case let .supported(name, host, _, kind, vision) = LiveRealtimeCapability.evaluate(
            provider: openAI, hasAPIKey: true, isSignedInChatGPT: false, offersMusterTools: true
        ) {
            #expect(name == "OpenAI")
            #expect(host == "api.openai.com")
            #expect(kind == .openAIRealtime)
            #expect(!vision)
        } else {
            Issue.record("Expected OpenAI with API key to support Realtime")
        }

        // Gemini + API key -> supported (.geminiLive, audio only while unverified continuous vision is disabled)
        if case let .supported(name, host, _, kind, vision) = LiveRealtimeCapability.evaluate(
            provider: gemini, hasAPIKey: true, isSignedInChatGPT: false, offersMusterTools: true
        ) {
            #expect(name == "Gemini")
            #expect(host == "generativelanguage.googleapis.com")
            #expect(kind == .geminiLive)
            #expect(!vision)
        } else {
            Issue.record("Expected Gemini with API key to support Gemini Live")
        }

        // Gemini without API key -> unsupported
        #expect(!LiveRealtimeCapability.evaluate(provider: gemini, hasAPIKey: false, isSignedInChatGPT: false, offersMusterTools: true).isSupported)

        // ChatGPT plan OAuth -> unsupported (honest fallback)
        let chatGPTResult = LiveRealtimeCapability.evaluate(
            provider: chatGPTPlan, hasAPIKey: false, isSignedInChatGPT: true, offersMusterTools: true
        )
        #expect(!chatGPTResult.isSupported)

        // Local CLI -> unsupported
        let cliResult = LiveRealtimeCapability.evaluate(
            provider: localCLI, hasAPIKey: false, isSignedInChatGPT: false, offersMusterTools: false
        )
        #expect(!cliResult.isSupported)

        // Anthropic -> unsupported (local speech + Anthropic chat stays available)
        let anthropicResult = LiveRealtimeCapability.evaluate(
            provider: anthropic, hasAPIKey: true, isSignedInChatGPT: false, offersMusterTools: true
        )
        #expect(!anthropicResult.isSupported)
    }

    // MARK: 10. Simulated 35-iteration warm + cold latency benchmark (zero-content metrics)

    @Test func simulatedLiveLatencyBenchmark35WarmPlusCold() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let listener = FakeLiveListener()
        let launcher = FakeAppLauncher(coldBundleIDs: ["com.apple.Safari"])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        model.setComputerUse(true)
        model.makeLiveListener = { listener }
        model.liveAppLauncher = launcher
        model.liveLatencySource = .simulated
        let leadID = try #require(model.agents.first?.id)

        model.startLive(for: leadID, desktopMode: .guide, permissions: LivePermissions(allowLocalAppLaunch: true))
        await eventually { model.liveSession?.micState == .listening }

        // 1 cold start + 35 warm alternating Safari / TextEdit switches = 36 total measured launches.
        for i in 0..<36 {
            let cmd = (i % 2 == 0) ? "Abre Safari" : "Ahora abre TextEdit"
            let expectedCount = i + 1
            model.submitLiveUtterance(cmd)
            await eventually {
                launcher.launchHistory.count == expectedCount
                    && model.liveLatencyTracker.allSamples().count == expectedCount
            }
        }

        let allSummary = model.liveLatencyTracker.summary(kind: .localOpenApp, source: .simulated)
        let warmSummary = model.liveLatencyTracker.summary(kind: .localOpenApp, source: .simulated, coldStart: false)
        let coldSummary = model.liveLatencyTracker.summary(kind: .localOpenApp, source: .simulated, coldStart: true)
        #expect(allSummary.count == 36)
        #expect(coldSummary.count == 1)
        #expect(warmSummary.count == 35)
        #expect(allSummary.errorCount == 0)
        #expect(warmSummary.p50Ms <= 1000)
        #expect(warmSummary.p95Ms <= 2000)
        #expect(coldSummary.maxMs > 0)
        model.stopLive()
    }

    // MARK: 11. Local safe https:// URL opening & strict rejection of unsafe schemes/hosts

    @Test func localPublicHTTPSURLOpeningAndStrictSafetyGuards() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        // Parser checks: valid public https:// & bare domains
        #expect(LiveCommandParser.parseFinal("Abre example.org en Safari", hasActiveTask: false) == .openURL(urlString: "https://example.org", browserQuery: "safari"))
        #expect(LiveCommandParser.parseFinal("Métete a github.com en Google Chrome", hasActiveTask: false) == .openURL(urlString: "https://github.com", browserQuery: "google chrome"))
        #expect(LiveCommandParser.parseFinal("Open apple.com", hasActiveTask: false) == .openURL(urlString: "https://apple.com", browserQuery: nil))

        // Strict rejections: dangerous schemes, loopback, credentials, files, negations, quotes
        for unsafe in [
            "Abre file:///etc/passwd",
            "Open javascript:alert(1)",
            "Open data:text/html,hi",
            "Abre http://localhost:3000",
            "Abre https://127.0.0.1",
            "Abre https://user:pass@example.com",
            "Abre Safari.app",
            "No abras example.org",
            #"Dijo "abre example.org""#,
        ] {
            if case .openURL = LiveCommandParser.parseFinal(unsafe, hasActiveTask: false) {
                Issue.record("Unsafe utterance must NEVER parse as local .openURL: \(unsafe)")
            }
        }

        // AppModel zero-network enforcement (Offline.Provider fails on ANY LLM call)
        let listener = FakeLiveListener()
        let launcher = FakeAppLauncher()
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        model.setComputerUse(true)
        model.makeLiveListener = { listener }
        model.liveAppLauncher = launcher
        let leadID = try #require(model.agents.first?.id)

        // Default allowLocalURLOpen == false -> refuses with 0 launches
        model.startLive(for: leadID, desktopMode: .guide, permissions: LivePermissions(allowLocalAppLaunch: true, allowLocalURLOpen: false))
        await eventually { model.liveSession?.micState == .listening }
        model.submitLiveUtterance("Abre example.org en Safari")
        try? await Task.sleep(for: .milliseconds(30))
        #expect(launcher.openedURLs.isEmpty)

        // Opt-in allowLocalURLOpen == true -> opens https://example.org locally in Safari with 0 LLM calls
        model.startLive(for: leadID, desktopMode: .guide, permissions: LivePermissions(allowLocalAppLaunch: true, allowLocalURLOpen: true))
        await eventually { model.liveSession?.micState == .listening }
        model.submitLiveUtterance("Abre example.org en Safari")
        await eventually { launcher.openedURLs.count == 1 }
        #expect(launcher.openedURLs[0].url == "https://example.org")
        #expect(launcher.openedURLs[0].browser == "safari")
        #expect(model.liveLatencyTracker.summary(kind: .localOpenURL, source: .simulated).successCount == 1)
        model.stopLive()
    }

    // MARK: 12. Live session safe-desktop grant: skips safe local edits (submit=false), ALWAYS asks on AXConfirm (submit=true) & blocks protected/handover

    @Test func sessionSafeDesktopGrantSkipsSafePromptsButStillBlocksSubmitProtectedAndHandOver() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let listener = FakeLiveListener()
        let launcher = FakeAppLauncher(frontmost: DesktopAppInstance(appName: "Notes", bundleID: "com.apple.Notes", processID: 4003))
        let fixture = DeterministicDesktopFixture()
        let missingCLI = FakeDesktop()
        missingCLI.installed = false

        let provider = GatedLiveProvider([
            .toolCall(name: "look_at_app", arguments: #"{"app":"Notes","reason":"Read current note"}"#),
            .toolCall(name: "type_in_app", arguments: #"{"app":"Notes","ref":"e1","text":"Q3 Launch","submit":false,"reason":"Update title"}"#),
            .toolCall(name: "look_at_app", arguments: #"{"app":"Notes","reason":"Check before submit"}"#),
            .toolCall(name: "type_in_app", arguments: #"{"app":"Notes","ref":"e1","text":"Q3 Launch","submit":true,"reason":"Submit form"}"#),
            .toolCall(name: "look_at_app", arguments: #"{"app":"Notes","reason":"Re-check before password"}"#),
            .toolCall(name: "type_in_app", arguments: #"{"app":"Notes","ref":"e3","text":"hunter2","reason":"Try password"}"#),
            .instant("Updated title, asked before submit, and stopped at password."),
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: missingCLI,
            nativeDesktopObserver: fixture
        ).offeringEveryTool()
        model.setComputerUse(true)
        model.makeLiveListener = { listener }
        model.liveAppLauncher = launcher
        let leadID = try #require(model.agents.first?.id)

        model.startLive(
            for: leadID,
            desktopMode: .background,
            permissions: LivePermissions(allowLocalAppLaunch: true, allowSessionSafeDesktop: true)
        )
        await eventually { model.liveSession?.micState == .listening }

        // 1. Safe local edit (submit: false) auto-approves under active unmuted Live Background turn,
        //    then submit: true (AXConfirm) MUST pause and pop an explicit approval card naming AXConfirm!
        model.submitLiveUtterance("Cambia el título a Q3 Launch")
        await eventually { model.pendingApproval(of: leadID) != nil }
        let submitCard = try #require(model.pendingApproval(of: leadID))
        #expect(submitCard.activity.subject.contains("AXConfirm"))
        #expect(fixture.dispatched.count == 1)
        #expect(fixture.dispatched[0].request.operation == .setValue(ref: "e1", text: "Q3 Launch"))
        #expect(fixture.dispatched[0].request.submit == false)

        // Deny the submit card -> submit: true is NEVER dispatched; password e3 ALSO fails closed!
        model.resolveApproval(submitCard.id, approve: false)
        await eventually { provider.callCount == 7 && model.liveSession?.workState == .idle }
        #expect(fixture.dispatched.count == 1)
        #expect(!fixture.dispatched.contains(where: { $0.request.submit }))
        #expect(!fixture.dispatched.contains(where: { $0.request.operation.targetRef == "e3" }))

        // Verify approval binding cryptographically separates submit=false from submit=true.
        let dispatchedReq = fixture.dispatched[0].request
        let writeOnlyBinding = DesktopApprovalBinding.matching(dispatchedReq, agentID: leadID, approvedAt: Date())
        let submitReq = DesktopOperationRequest(
            sessionID: dispatchedReq.sessionID,
            target: dispatchedReq.target,
            generation: dispatchedReq.generation,
            operation: dispatchedReq.operation,
            expectedEffect: dispatchedReq.expectedEffect,
            reason: dispatchedReq.reason,
            submit: true
        )
        #expect(writeOnlyBinding.payloadDigest != submitReq.payloadDigest)

        // 2. Entering handover permanently revokes allowSessionSafeDesktop for this Live session.
        model.pauseLiveForHandOver()
        #expect(model.liveSession?.permissions.allowSessionSafeDesktop == false)
        model.resumeLiveAfterHandOver()
        #expect(model.liveSession?.permissions.allowSessionSafeDesktop == false)

        // Closing Live cleans up completely.
        model.stopLive()
        #expect(model.liveSession == nil)
    }

    // MARK: 13. Multimodal Realtime boundaries: JPEG validation, in-flight frame invalidation, zero unverified vision capture, remote open_app/open_url refused

    @Test func multimodalRealtimePCM16AudioVisionBoundariesAndFencedTools() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }

        // 1. Verify OpenAI Realtime & Gemini Live wire payload builders offline.
        let openAISetup = OpenAIRealtimeTransport.buildSessionUpdatePayload(instructions: "Be brief", enableAudioInput: true)
        let openAISession = try #require(openAISetup["session"] as? [String: Any])
        #expect((openAISession["input_audio_format"] as? String) == "pcm16")
        #expect(openAISession["turn_detection"] != nil)
        // Remote tool specs MUST NOT expose open_app or open_url (only stop_task).
        let openAIToolNames = LiveRealtimeToolSpecs.openAITools.compactMap { $0["name"] as? String }
        let geminiToolNames = LiveRealtimeToolSpecs.geminiFunctionDeclarations.compactMap { $0["name"] as? String }
        #expect(openAIToolNames == ["stop_task"])
        #expect(geminiToolNames == ["stop_task"])

        let geminiSetup = GeminiLiveTransport.buildSetupPayload(model: "gemini-2.5-flash", instructions: "Be brief")
        let geminiSetupObj = try #require(geminiSetup["setup"] as? [String: Any])
        #expect((geminiSetupObj["model"] as? String) == "models/gemini-2.5-flash")
        let geminiAudio = GeminiLiveTransport.buildRealtimeAudioPayload(pcm16Data: Data([0x01, 0x02]), sampleRate: 16_000)
        #expect(geminiAudio["realtimeInput"] != nil)
        #expect(GeminiLiveTransport.buildRealtimeVisionPayload(jpegData: Data([0xFF, 0xD8, 0xFF, 0xE0])) != nil)
        // PNG magic bytes MUST be rejected before labeling as image/jpeg!
        let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        #expect(GeminiLiveTransport.buildRealtimeVisionPayload(jpegData: pngHeader) == nil)
        // Oversized vision frames (>150 KB) MUST be rejected.
        var hugeJPEG = Data([0xFF, 0xD8, 0xFF])
        hugeJPEG.append(Data(repeating: 0xAA, count: 160_000))
        #expect(GeminiLiveTransport.buildRealtimeVisionPayload(jpegData: hugeJPEG) == nil)

        // 2. Unit-test LiveVisionStreamer in-flight capture invalidation with a deterministic barrier:
        //    changing captureToken while captureFrame is suspended MUST discard the frame.
        final class VisionBarrierBox: @unchecked Sendable {
            private let lock = NSLock()
            private var _token = "session-1:Safari"
            var token: String {
                get { lock.withLock { _token } }
                set { lock.withLock { _token = newValue } }
            }
        }
        let tokenBox = VisionBarrierBox()
        let streamer = LiveVisionStreamer(minIntervalSeconds: 0.05)
        var captureStarted = false
        var releaseCapture: CheckedContinuation<Void, Never>?
        var sentFrames: [Data] = []
        streamer.start(
            canCapture: { true },
            captureToken: { tokenBox.token },
            captureFrame: {
                captureStarted = true
                await withCheckedContinuation { cont in
                    releaseCapture = cont
                }
                return (Data([0xFF, 0xD8, 0xFF, 0xE0]), "frame-1")
            },
            sendFrame: { data in
                sentFrames.append(data)
            }
        )
        await eventually { captureStarted && releaseCapture != nil }
        // Mutate token (e.g. target switch / mute / handover) while capture is in flight.
        tokenBox.token = "session-1:1Password"
        releaseCapture?.resume()
        releaseCapture = nil
        try await Task.sleep(for: .milliseconds(30))
        streamer.stop()
        #expect(sentFrames.isEmpty)

        // 3. End-to-end AppModel Live wiring with FakeMultimodalTransport + FakeScreenCaptureBridge
        //    on a Gemini provider with Notes (containing a password field):
        //    unverified continuous vision MUST produce 0 captures and 0 vision frames!
        final class FakeMultimodalTransport: LiveRealtimeTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var _connected = false
            private var _onEvent: (@Sendable (LiveRealtimeEvent) -> Void)?
            private var _audioChunks: [Data] = []
            private var _visionFrames: [Data] = []
            private var _toolResults: [(id: String, name: String, output: String)] = []

            var isConnected: Bool { lock.withLock { _connected } }
            var audioChunks: [Data] { lock.withLock { _audioChunks } }
            var visionFrames: [Data] { lock.withLock { _visionFrames } }
            var toolResults: [(id: String, name: String, output: String)] { lock.withLock { _toolResults } }

            func connect(
                endpointHost: String, model: String, apiKey: String, instructions: String,
                enableAudioInput: Bool, enableVisionFrames: Bool,
                onEvent: @escaping @Sendable (LiveRealtimeEvent) -> Void
            ) async throws {
                lock.withLock {
                    _connected = true
                    _onEvent = onEvent
                }
                onEvent(.connected)
            }
            func sendUserText(_ text: String) async throws {}
            func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async throws {
                lock.withLock { _audioChunks.append(pcmData) }
            }
            func sendVisionFrameJPEG(_ jpegData: Data) async throws {
                lock.withLock { _visionFrames.append(jpegData) }
            }
            func sendToolResult(callID: String, name: String, output: String) async throws {
                lock.withLock { _toolResults.append((callID, name, output)) }
            }
            func cancelActiveResponse() async {}
            func disconnect() {
                lock.withLock { _connected = false; _onEvent = nil }
            }
            func emit(_ event: LiveRealtimeEvent) {
                let cb = lock.withLock { _onEvent }
                cb?(event)
            }
        }

        let listener = FakeLiveListener()
        let launcher = FakeAppLauncher(frontmost: DesktopAppInstance(appName: "Notes", bundleID: "com.example.Notes", processID: 4100))
        let transport = FakeMultimodalTransport()
        let fixture = DeterministicDesktopFixture()
        fixture.setBackend(capabilities: [.observeAX, .captureWindow], supportsCapture: true, supportedModes: [])
        let screen = FakeScreenCaptureBridge()
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            desktop: FakeDesktop(),
            nativeDesktopObserver: fixture,
            desktopCapturer: GuardedDesktopCapturer(bridge: screen)
        )
        model.setComputerUse(true)
        model.makeLiveListener = { listener }
        model.liveAppLauncher = launcher
        model.makeLiveRealtimeTransport = { _ in transport }

        var geminiProvider = try #require(model.providers.first)
        geminiProvider.name = "Gemini"
        geminiProvider.baseURL = URL(string: "https://generativelanguage.googleapis.com/v1beta/openai")!
        geminiProvider.defaultModel = "gemini-2.5-flash"
        model.updateProvider(geminiProvider)
        var lead = try #require(model.agents.first)
        lead.providerID = geminiProvider.id
        lead.model = geminiProvider.defaultModel
        model.updateAgent(lead)
        let leadID = lead.id

        model.startLive(
            for: leadID,
            desktopMode: .guide,
            permissions: LivePermissions(
                allowLocalAppLaunch: true,
                allowLocalURLOpen: true,
                allowRemoteRealtimeAudio: true,
                allowLiveVisionFrames: true
            )
        )
        await eventually { model.liveSession?.micState == .listening && model.liveSession?.realtimeStatus.isConnected == true }
        #expect(model.liveSession?.permissions.allowLiveVisionFrames == false)

        // PCM16 audio chunk streams while listening; unverified screen capture stays at 0.
        listener.emit(.pcm16Audio(Data([0x10, 0x20, 0x30, 0x40]), sampleRate: 16_000))
        await eventually { transport.audioChunks.count == 1 }
        #expect(screen.captureCount == 0)
        #expect(transport.visionFrames.isEmpty)

        // Remote model calling open_app or open_url MUST be refused EVEN when listening and
        // EVEN when allowLocalAppLaunch/allowLocalURLOpen are enabled for the human speaker!
        transport.emit(.toolCall(id: "tc-app-listening", name: "open_app", argumentsJSON: #"{"app":"Safari"}"#))
        transport.emit(.toolCall(id: "tc-url-listening", name: "open_url", argumentsJSON: #"{"url":"https://example.org"}"#))
        // Duplicate callID MUST be ignored.
        transport.emit(.toolCall(id: "tc-app-listening", name: "open_app", argumentsJSON: #"{"app":"Safari"}"#))
        await eventually { transport.toolResults.count == 2 }
        #expect(launcher.launchHistory.isEmpty)
        #expect(launcher.openedURLs.isEmpty)
        #expect(transport.toolResults.allSatisfy { $0.output.contains("Refused") })

        // Muting stops PCM16 streaming and refuses remote tool calls (including open_app & stop_task).
        model.toggleLiveMute()
        listener.emit(.pcm16Audio(Data([0x99, 0x88]), sampleRate: 16_000))
        transport.emit(.toolCall(id: "tc-app-muted", name: "open_app", argumentsJSON: #"{"app":"Safari"}"#))
        await eventually { transport.toolResults.count == 3 }
        #expect(transport.audioChunks.count == 1)
        #expect(launcher.launchHistory.isEmpty)
        #expect(transport.toolResults[2].output.contains("Refused"))

        // Closing Live disconnects transport immediately.
        model.stopLive()
        #expect(!transport.isConnected)
    }

    // MARK: 14. Audit regressions: one-utterance-one-final, stop/close/error/disable boundaries, idle chat preservation, ordinary chat isolation, Guide read-only, end-of-speech latency

    @Test func oneUtteranceOneFinalDoesNotDuplicateAfterEndpointing() {
        var s = LiveSpeechSegmenter()
        let text = "Abre Safari"
        _ = s.ingestRecognizerTranscript(fullText: text, isFinal: false, nowNanos: 1_000_000_000)
        let first = s.checkEndpointing(nowNanos: 1_600_000_000, pauseSeconds: 0.4, currentFullTextLength: text.count)
        #expect(first != nil)
        let repeated = s.ingestRecognizerTranscript(fullText: text, isFinal: true, nowNanos: 1_700_000_000)
        #expect(repeated.isEmpty)
    }

    @Test(arguments: ["close", "stop", "close-url", "stop-url", "error", "interrupted", "disable"])
    func liveLifecycleAndCancelBoundaries(_ op: String) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let listener = FakeLiveListener()
        let launcher = FakeAppLauncher()
        let provider = ScriptedProvider(text: "OK")
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider })
        model.makeLiveListener = { listener }
        model.liveAppLauncher = launcher
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)
        model.startLive(
            for: id,
            desktopMode: .guide,
            permissions: LivePermissions(allowLocalAppLaunch: true, allowLocalURLOpen: true)
        )
        defer { model.stopLive() }
        await eventually { model.liveSession?.micState == .listening }
        let session = try #require(model.liveSession)

        switch op {
        case "close", "stop":
            model.submitLiveUtterance("Abre Safari")
            if op == "close" { model.stopLive() } else { model.stopLiveTask() }
            // Yield across MainActor turns so any uncancelled task would run.
            for _ in 0..<5 { await Task.yield() }
            #expect(launcher.launchHistory.isEmpty)

        case "close-url", "stop-url":
            model.submitLiveUtterance("Abre example.org en Safari")
            if op == "close-url" { model.stopLive() } else { model.stopLiveTask() }
            for _ in 0..<5 { await Task.yield() }
            #expect(launcher.openedURLs.isEmpty)

        case "error", "interrupted":
            if op == "error" {
                model.handleLiveAudioEvent(.error("broken"), sessionID: session.id, generation: session.generation)
            } else {
                model.handleLiveAudioEvent(.interrupted(reason: "audio route lost"), sessionID: session.id, generation: session.generation)
            }
            #expect(!listener.isRunning)
            #expect(model.microphoneOwner == .none)

        default: // "disable"
            model.setComputerUse(false)
            #expect(model.liveSession == nil)
            #expect(!listener.isRunning)
            #expect(model.microphoneOwner == .none)
            model.submitLiveUtterance("Abre Safari")
            model.submitLiveUtterance("Abre example.org en Safari")
            for _ in 0..<5 { await Task.yield() }
            #expect(launcher.launchHistory.isEmpty)
            #expect(launcher.openedURLs.isEmpty)
        }
    }

    @Test func idleLiveClosePreservesInFlightOrdinaryChat() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let listener = FakeLiveListener()
        let provider = GatedProvider(answer: "normal reply")
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider })
        model.makeLiveListener = { listener }
        let id = try #require(model.agents.first?.id)

        model.send("normal request", to: id)
        await eventually { provider.isWaiting }
        try #require(provider.isWaiting)

        model.startLive(for: id)
        await eventually { model.liveSession?.micState == .listening }
        model.stopLive()

        provider.release()
        await model.waitForReply(id)
        let reply = model.messages(for: id).last?.content
        #expect(reply == "normal reply")
    }

    @Test(arguments: [true, false])
    func ordinaryChatNeverInheritsLiveDesktopPrivileges(muted: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let listener = FakeLiveListener()
        let fixture = DeterministicDesktopFixture()
        let cli = FakeDesktop()
        cli.installed = false
        let provider = ScriptedProvider([
            [call("look_at_app", #"{"app":"Notes"}"#)],
            [call("type_in_app", #"{"app":"Notes","ref":"e1","text":"June","submit":true}"#)],
            [.text("Done")],
        ])
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in provider },
            desktop: cli,
            nativeDesktopObserver: fixture
        ).offeringEveryTool()
        model.makeLiveListener = { listener }
        model.liveAppLauncher = FakeAppLauncher()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.startLive(
            for: id,
            desktopMode: muted ? .guide : .background,
            permissions: LivePermissions(allowSessionSafeDesktop: true)
        )
        defer { model.stopLive() }
        await eventually { model.liveSession?.micState == .listening }
        if muted { model.toggleLiveMute() }

        // Ordinary chat turn on the same teammate MUST NOT inherit Live's safe-desktop grant.
        model.send("Normal chat", to: id)
        for _ in 0..<2 {
            await eventually { model.pendingApproval(of: id) != nil || provider.received.count >= 3 }
            if let card = model.pendingApproval(of: id) {
                model.resolveApproval(card.id, approve: false)
            } else {
                break
            }
        }
        await model.waitForReply(id)
        #expect(fixture.observations.isEmpty)
        #expect(fixture.dispatched.isEmpty)
    }

    @Test(arguments: [false, true])
    func liveGuideStaysReadOnlyEvenWhenOtherAppsDisabled(disable: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let listener = FakeLiveListener()
        let provider = ScriptedProvider([
            [call("remember", #"{"fact":"review sentinel"}"#)],
            [.text("Done")],
        ])
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed, makeProvider: { _, _ in provider })
        model.makeLiveListener = { listener }
        model.liveAppLauncher = FakeAppLauncher()
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)

        model.startLive(for: id, desktopMode: .guide)
        defer { model.stopLive() }
        await eventually { model.liveSession?.micState == .listening }
        if disable { model.setComputerUse(false) }

        model.submitLiveUtterance("Dime dónde escribir")
        await eventually { provider.received.count >= 2 || model.liveSession == nil }
        await model.waitForReply(id)
        let changed = model.memories(of: id).contains { $0.text == "review sentinel" }
        #expect(!changed)
    }

    @Test func endOfSpeechToVisibleEffectLatencyMeasuredSeparately() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let listener = FakeLiveListener()
        let launcher = FakeAppLauncher()
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        model.setComputerUse(true)
        model.makeLiveListener = { listener }
        model.liveAppLauncher = launcher
        model.liveLatencySource = .simulated
        let id = try #require(model.agents.first?.id)

        model.startLive(for: id, desktopMode: .guide, permissions: LivePermissions(allowLocalAppLaunch: true))
        defer { model.stopLive() }
        await eventually { model.liveSession?.micState == .listening }

        // Simulate realistic 450 ms speech endpointing pause prior to transcription arrival.
        let now = LiveLatencyTracker.monotonicNanos()
        let speechEnd = now - 450_000_000
        model.submitLiveUtterance("Abre Safari", speechEndNanos: speechEnd, transcribedNanos: now)
        await eventually { launcher.launchHistory == ["com.apple.Safari"] && model.liveLatencyTracker.allSamples().count == 1 }

        let sample = try #require(model.liveLatencyTracker.allSamples().first)
        #expect(sample.endpointingMs >= 445.0)
        #expect(sample.totalMs >= sample.endpointingMs)
        #expect(sample.dispatchMs > 0)
        #expect(sample.confirmationMs > 0)
        #expect(sample.succeeded)
    }

    // MARK: 15. Audit 48d6023 regressions: nested takeover, ordered bounded audio queue, permission denial & late connect, ordinary run protection, WorkspaceAppLauncher cancellation

    @Test(arguments: [true, false])
    func nestedHandOverKeepsLivePausedUntilLastHandOverEnds(resolveFirstFirst: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let listener = FakeLiveListener()
        let launcher = FakeAppLauncher()
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        model.setComputerUse(true)
        model.makeLiveListener = { listener }
        model.liveAppLauncher = launcher
        let leadID = try #require(model.agents.first?.id)
        model.startLive(for: leadID, permissions: LivePermissions(allowLocalAppLaunch: true))
        defer { model.stopLive() }
        await model.liveListenTask?.value
        #expect(model.liveSession?.micState == .listening)

        let a = model.addAgent()
        let b = model.addAgent()
        let t1 = Task { await model.handOver("Notes", task: "Enter code A", generation: 0, mode: nil, as: a) }
        await eventually { model.pendingApproval(of: a.id) != nil }
        let first = try #require(model.pendingApproval(of: a.id))

        let t2 = Task { await model.handOver("TextEdit", task: "Enter code B", generation: 0, mode: nil, as: b) }
        await eventually { model.pendingApproval(of: b.id) != nil }
        let second = try #require(model.pendingApproval(of: b.id))

        if resolveFirstFirst {
            model.resolveApproval(first.id, approve: true)
            _ = await t1.value
        } else {
            model.resolveApproval(second.id, approve: true)
            _ = await t2.value
        }

        // One handover is still active: Live MUST stay paused and muted, and late utterances ignored.
        #expect(model.desktopCoordinator.controller.isHandOverSuspended)
        #expect(listener.isMuted)
        #expect(model.liveSession?.micState == .pausedForHandOver)
        model.submitLiveUtterance("Abre Safari")
        for _ in 0..<5 { await Task.yield() }
        #expect(launcher.launchHistory.isEmpty)

        // Resolve the remaining handover -> NOW Live resumes listening cleanly.
        if resolveFirstFirst {
            model.resolveApproval(second.id, approve: true)
            _ = await t2.value
        } else {
            model.resolveApproval(first.id, approve: true)
            _ = await t1.value
        }
        #expect(!model.desktopCoordinator.controller.isHandOverSuspended)
        #expect(model.liveSession?.micState == .listening)
        #expect(!listener.isMuted)
    }

    @Test func nestedHandOverPreservesManualMuteStartDuringHandOverAndCloseDuringHandOver() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let listener1 = FakeLiveListener()
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        model.setComputerUse(true)
        model.makeLiveListener = { listener1 }
        let leadID = try #require(model.agents.first?.id)
        let a = model.addAgent()
        let b = model.addAgent()

        // 1. User manually mutes BEFORE two nested handovers -> must stay muted after BOTH finish.
        model.startLive(for: leadID)
        await model.liveListenTask?.value
        model.toggleLiveMute()
        #expect(model.liveSession?.micState == .muted)
        #expect(listener1.isMuted)

        let t1 = Task { await model.handOver("Notes", task: "Secret A", generation: 0, mode: nil, as: a) }
        await eventually { model.pendingApproval(of: a.id) != nil }
        let cardA = try #require(model.pendingApproval(of: a.id))
        let t2 = Task { await model.handOver("TextEdit", task: "Secret B", generation: 0, mode: nil, as: b) }
        await eventually { model.pendingApproval(of: b.id) != nil }
        let cardB = try #require(model.pendingApproval(of: b.id))

        model.resolveApproval(cardA.id, approve: true)
        _ = await t1.value
        #expect(model.liveSession?.micState == .pausedForHandOver)
        #expect(listener1.isMuted)

        model.resolveApproval(cardB.id, approve: false)
        _ = await t2.value
        #expect(!model.desktopCoordinator.controller.isHandOverSuspended)
        #expect(model.liveSession?.micState == .muted)
        #expect(listener1.isMuted)
        model.stopLive()

        // 2. Starting Live DURING an active handover starts paused & muted; closing during handover never revives.
        let listener2 = FakeLiveListener()
        model.makeLiveListener = { listener2 }
        let t3 = Task { await model.handOver("Notes", task: "Active secret", generation: 0, mode: nil, as: a) }
        await eventually { model.pendingApproval(of: a.id) != nil }
        let card3 = try #require(model.pendingApproval(of: a.id))

        model.startLive(for: leadID)
        await model.liveListenTask?.value
        #expect(model.liveSession?.micState == .pausedForHandOver)
        #expect(listener2.isMuted)

        model.stopLive()
        model.resolveApproval(card3.id, approve: true)
        _ = await t3.value
        #expect(model.liveSession == nil)
        #expect(!listener2.isRunning)
    }

    @Test func orderedBoundedAudioQueueInvalidatesOnMuteHandOverAndCloseWithBarrier() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }

        final class GatedAudioTransport: LiveRealtimeTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var _connected = false
            private var _sent: [Data] = []
            private var _gateNextSend = false
            private var _sendEntered = false
            private var _sendCont: CheckedContinuation<Void, Never>?

            var isConnected: Bool { lock.withLock { _connected } }
            var sent: [Data] { lock.withLock { _sent } }
            var sendEntered: Bool { lock.withLock { _sendEntered } }

            func gateNextSend() {
                lock.withLock {
                    _gateNextSend = true
                    _sendEntered = false
                }
            }

            func releaseSend() {
                let cont = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                    let c = _sendCont
                    _sendCont = nil
                    _gateNextSend = false
                    return c
                }
                cont?.resume()
            }

            func connect(
                endpointHost: String, model: String, apiKey: String, instructions: String,
                enableAudioInput: Bool, enableVisionFrames: Bool,
                onEvent: @escaping @Sendable (LiveRealtimeEvent) -> Void
            ) async throws {
                lock.withLock { _connected = true }
                onEvent(.connected)
            }
            func sendUserText(_ text: String) async throws {}
            func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async throws {
                let shouldGate = lock.withLock { () -> Bool in
                    _sent.append(pcmData)
                    if _gateNextSend {
                        _gateNextSend = false
                        _sendEntered = true
                        return true
                    }
                    return false
                }
                if shouldGate {
                    await withCheckedContinuation { cont in
                        lock.withLock { _sendCont = cont }
                    }
                }
            }
            func sendVisionFrameJPEG(_ jpegData: Data) async throws {}
            func sendToolResult(callID: String, name: String, output: String) async throws {}
            func cancelActiveResponse() async {}
            func disconnect() {
                lock.withLock { _connected = false }
                releaseSend()
            }
        }

        let listener = FakeLiveListener()
        let transport = GatedAudioTransport()
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        model.makeLiveListener = { listener }
        model.makeLiveRealtimeTransport = { _ in transport }
        var config = try #require(model.providers.first)
        config.baseURL = URL(string: "https://generativelanguage.googleapis.com/v1beta/openai")!
        model.updateProvider(config)
        var lead = try #require(model.agents.first)
        lead.providerID = config.id
        model.updateAgent(lead)

        model.startLive(for: lead.id, permissions: LivePermissions(allowRemoteRealtimeAudio: true))
        defer { model.stopLive() }
        await model.liveListenTask?.value
        await model.liveRealtimeTask?.value
        try #require(transport.isConnected)
        let session = try #require(model.liveSession)

        // 1. Same-MainActor-turn enqueue + mute: queued chunk MUST NEVER reach transport.
        model.handleLiveAudioEvent(.pcm16Audio(Data([1, 2]), sampleRate: 16_000), sessionID: session.id, generation: session.generation)
        model.toggleLiveMute()
        for _ in 0..<5 { await Task.yield() }
        #expect(transport.sent.isEmpty)

        // 2. Unmute -> chunk 1 enters gated send; chunks 2 and 3 queue behind it; mute BEFORE releasing
        //    barrier MUST invalidate chunks 2 and 3 so only chunk 1 was ever dispatched!
        model.toggleLiveMute()
        transport.gateNextSend()
        model.handleLiveAudioEvent(.pcm16Audio(Data([0xA1]), sampleRate: 16_000), sessionID: session.id, generation: session.generation)
        model.handleLiveAudioEvent(.pcm16Audio(Data([0xA2]), sampleRate: 16_000), sessionID: session.id, generation: session.generation)
        model.handleLiveAudioEvent(.pcm16Audio(Data([0xA3]), sampleRate: 16_000), sessionID: session.id, generation: session.generation)
        await eventually { transport.sendEntered }
        model.toggleLiveMute()
        transport.releaseSend()
        for _ in 0..<5 { await Task.yield() }
        #expect(transport.sent == [Data([0xA1])])

        // 3. Unmute -> multiple chunks sent while listening arrive in strict FIFO order.
        model.toggleLiveMute()
        model.handleLiveAudioEvent(.pcm16Audio(Data([0xB1]), sampleRate: 16_000), sessionID: session.id, generation: session.generation)
        model.handleLiveAudioEvent(.pcm16Audio(Data([0xB2]), sampleRate: 16_000), sessionID: session.id, generation: session.generation)
        await eventually { transport.sent.count == 3 }
        #expect(transport.sent == [Data([0xA1]), Data([0xB1]), Data([0xB2])])
    }

    @Test func initialPermissionDeniedAndLateTransportConnectReleaseTransport() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }

        final class GatedConnectTransport: LiveRealtimeTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var _connected = false
            private var _connectCalls = 0
            private var _disconnectCalls = 0
            private var _gateConnect = false
            private var _connectEntered = false
            private var _connectCont: CheckedContinuation<Void, Never>?

            var isConnected: Bool { lock.withLock { _connected } }
            var connectCalls: Int { lock.withLock { _connectCalls } }
            var disconnectCalls: Int { lock.withLock { _disconnectCalls } }
            var connectEntered: Bool { lock.withLock { _connectEntered } }

            init(gateConnect: Bool = false) {
                _gateConnect = gateConnect
            }

            func releaseConnect() {
                let cont = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                    let c = _connectCont
                    _connectCont = nil
                    return c
                }
                cont?.resume()
            }

            func connect(
                endpointHost: String, model: String, apiKey: String, instructions: String,
                enableAudioInput: Bool, enableVisionFrames: Bool,
                onEvent: @escaping @Sendable (LiveRealtimeEvent) -> Void
            ) async throws {
                let shouldGate = lock.withLock { () -> Bool in
                    _connectCalls += 1
                    if _gateConnect {
                        _connectEntered = true
                        return true
                    }
                    return false
                }
                if shouldGate {
                    await withCheckedContinuation { cont in
                        lock.withLock { _connectCont = cont }
                    }
                }
                lock.withLock { _connected = true }
                onEvent(.connected)
            }
            func sendUserText(_ text: String) async throws {}
            func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async throws {}
            func sendVisionFrameJPEG(_ jpegData: Data) async throws {}
            func sendToolResult(callID: String, name: String, output: String) async throws {}
            func cancelActiveResponse() async {}
            func disconnect() {
                lock.withLock {
                    _connected = false
                    _disconnectCalls += 1
                }
            }
        }

        // 1. Initial permission denied: Realtime transport MUST NOT connect at all.
        let deniedListener = FakeLiveListener(shouldDeny: true)
        let deniedTransport = GatedConnectTransport()
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        model.makeLiveListener = { deniedListener }
        model.makeLiveRealtimeTransport = { _ in deniedTransport }
        var config = try #require(model.providers.first)
        config.baseURL = URL(string: "https://generativelanguage.googleapis.com/v1beta/openai")!
        model.updateProvider(config)
        var lead = try #require(model.agents.first)
        lead.providerID = config.id
        model.updateAgent(lead)

        model.startLive(for: lead.id, permissions: LivePermissions(allowRemoteRealtimeAudio: true))
        await model.liveListenTask?.value
        await model.liveRealtimeTask?.value
        guard case .permissionDenied = model.liveSession?.micState else {
            Issue.record("Expected permissionDenied micState")
            return
        }
        #expect(!deniedTransport.isConnected)
        #expect(deniedTransport.connectCalls == 0)
        #expect(model.microphoneOwner == .none)
        model.stopLive()

        // 2. Late transport connect completing AFTER stopLive(): MUST immediately disconnect!
        let okListener = FakeLiveListener()
        let lateTransport = GatedConnectTransport(gateConnect: true)
        model.makeLiveListener = { okListener }
        model.makeLiveRealtimeTransport = { _ in lateTransport }
        model.startLive(for: lead.id, permissions: LivePermissions(allowRemoteRealtimeAudio: true))
        await model.liveListenTask?.value
        await eventually { lateTransport.connectEntered }
        let realtimeTask = model.liveRealtimeTask
        model.stopLive()
        lateTransport.releaseConnect()
        await realtimeTask?.value
        #expect(!lateTransport.isConnected)
        #expect(lateTransport.disconnectCalls >= 1)
    }

    @Test func voiceDoesNotReplaceOrdinaryChatRunButStillReplacesLiveOwnedRun() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let listener = FakeLiveListener()
        let gatedOrdinary = GatedProvider(answer: "normal reply")
        let liveProvider = GatedLiveProvider([
            .slowThen("Buscando hoteles en Madrid…"),
            .instant("Aquí tienes hoteles en Barcelona."),
        ])
        final class ProviderSwitchBox: @unchecked Sendable {
            private let lock = NSLock()
            private var _useLive = false
            var useLive: Bool {
                get { lock.withLock { _useLive } }
                set { lock.withLock { _useLive = newValue } }
            }
        }
        let switchBox = ProviderSwitchBox()
        let model = AppModel.offline(
            store: store,
            secrets: MemorySecrets.keyed,
            makeProvider: { _, _ in
                if switchBox.useLive { return liveProvider }
                return gatedOrdinary
            }
        )
        model.makeLiveListener = { listener }
        model.liveAppLauncher = FakeAppLauncher()
        let id = try #require(model.agents.first?.id)

        // 1. Ordinary chat in flight -> speaking in Live MUST NOT cancel or mix into it!
        model.send("normal request", to: id)
        await eventually { gatedOrdinary.isWaiting }
        let ordinaryRun = try #require(model.runs[id])

        model.startLive(for: id)
        defer { model.stopLive() }
        await model.liveListenTask?.value
        model.submitLiveUtterance("Dime qué hora es")
        #expect(!ordinaryRun.isCancelled)
        gatedOrdinary.release()
        await ordinaryRun.value
        #expect(model.messages(for: id).last?.content == "normal reply")

        // 2. Once ordinary chat finished, a Live-owned run CAN be replaced by a mid-flight voice correction.
        switchBox.useLive = true
        model.submitLiveUtterance("Busca hoteles en Madrid")
        await eventually { liveProvider.callCount == 1 && model.liveSession?.workState.isBusy == true }
        model.submitLiveUtterance("mejor en Barcelona")
        await eventually { liveProvider.callCount == 2 && model.liveSession?.workState == .idle }
        #expect(liveProvider.cancelledStreams >= 1)
        #expect(model.messages(for: id).last?.content == "Aquí tienes hoteles en Barcelona.")
    }

    @Test func workspaceAppLauncherHonorsCancellationBeforeOpenAndActivateFallback() async throws {
        final class HookState: @unchecked Sendable {
            private let lock = NSLock()
            var openCalls = 0
            var activateCalls = 0
            var openEntered = false
            var releaseOpen: CheckedContinuation<Void, Never>?

            func recordOpen() { lock.withLock { openCalls += 1 } }
            func recordActivate() { lock.withLock { activateCalls += 1 } }
            func markOpenEntered(_ cont: CheckedContinuation<Void, Never>) {
                lock.withLock {
                    openEntered = true
                    releaseOpen = cont
                }
            }
            func isOpenEntered() -> Bool { lock.withLock { openEntered } }
            func resumeOpen() {
                let c = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                    let cont = releaseOpen
                    releaseOpen = nil
                    return cont
                }
                c?.resume()
            }
        }

        let record = InstalledAppRecord(
            bundleID: "com.example.BenchApp",
            displayName: "BenchApp",
            localizedNames: ["BenchApp"],
            bundleURL: URL(fileURLWithPath: "/Applications/BenchApp.app"),
            isRunning: true,
            processID: 4242
        )

        // 1. Pre-cancelled task MUST return cancelled without invoking openApplication or activate.
        let state1 = HookState()
        let hooks1 = WorkspaceAppLauncher.WorkspaceDispatchHooks(
            findRunning: { _ in (pid: 4242, unhide: {}, activate: { state1.recordActivate(); return true }) },
            openApplication: { _, _ in state1.recordOpen(); return 4242 },
            openURLWithApp: { _, _, _ in state1.recordOpen(); return 4242 },
            frontmostBundleID: { nil },
            defaultBrowserURL: { _ in nil }
        )
        let launcher1 = WorkspaceAppLauncher(hooks: hooks1)
        let cancelledTask = Task {
            await withTaskCancellationHandler {
                await Task.yield()
                return await launcher1.activateOrLaunch(record)
            } onCancel: {}
        }
        cancelledTask.cancel()
        _ = await cancelledTask.value
        #expect(state1.openCalls == 0)
        #expect(state1.activateCalls == 0)

        // 2. Cancellation occurring while openApplication fails MUST prevent the fallback running.activate()!
        let state2 = HookState()
        let hooks2 = WorkspaceAppLauncher.WorkspaceDispatchHooks(
            findRunning: { _ in (pid: 4242, unhide: {}, activate: { state2.recordActivate(); return true }) },
            openApplication: { _, _ in
                state2.recordOpen()
                await withCheckedContinuation { cont in
                    state2.markOpenEntered(cont)
                }
                throw CancellationError()
            },
            openURLWithApp: { _, _, _ in 4242 },
            frontmostBundleID: { nil },
            defaultBrowserURL: { _ in nil }
        )
        let launcher2 = WorkspaceAppLauncher(hooks: hooks2)
        let fallbackTask = Task {
            await launcher2.activateOrLaunch(record)
        }
        await eventually { state2.isOpenEntered() }
        fallbackTask.cancel()
        state2.resumeOpen()
        _ = await fallbackTask.value
        #expect(state2.openCalls == 1)
        #expect(state2.activateCalls == 0)
    }

    // MARK: 16. Audit 5e2ec8e regressions: origin-stamped callback invalidation, drain consumer isolation, segmenter no-replay after mute, full sensitive permission expiry on handover

    @Test(arguments: ["mute", "handover", "close", "pause"])
    func queuedAudioCallbackStampedAtOriginRejectedAcrossMuteHandoverAndClose(_ transition: String) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }

        final class RecordingTransport: LiveRealtimeTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var _connected = false
            private var _audioChunks: [Data] = []
            var isConnected: Bool { lock.withLock { _connected } }
            var audioChunks: [Data] { lock.withLock { _audioChunks } }

            func connect(
                endpointHost: String, model: String, apiKey: String, instructions: String,
                enableAudioInput: Bool, enableVisionFrames: Bool,
                onEvent: @escaping @Sendable (LiveRealtimeEvent) -> Void
            ) async throws {
                lock.withLock { _connected = true }
                onEvent(.connected)
            }
            func sendUserText(_ text: String) async throws {}
            func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async throws {
                lock.withLock { _audioChunks.append(pcmData) }
            }
            func sendVisionFrameJPEG(_ jpegData: Data) async throws {}
            func sendToolResult(callID: String, name: String, output: String) async throws {}
            func cancelActiveResponse() async {}
            func disconnect() { lock.withLock { _connected = false } }
        }

        let listener = FakeLiveListener()
        let launcher = FakeAppLauncher()
        let transport = RecordingTransport()
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        model.makeLiveListener = { listener }
        model.liveAppLauncher = launcher
        model.makeLiveRealtimeTransport = { _ in transport }
        var config = try #require(model.providers.first)
        config.baseURL = URL(string: "https://generativelanguage.googleapis.com/v1beta/openai")!
        model.updateProvider(config)
        var lead = try #require(model.agents.first)
        lead.providerID = config.id
        model.updateAgent(lead)
        model.setComputerUse(true)

        model.startLive(for: lead.id, desktopMode: transition == "pause" ? .drive : .guide,
                        permissions: LivePermissions(allowLocalAppLaunch: true, allowRemoteRealtimeAudio: true,
                                                     allowFullLiveDrive: transition == "pause"))
        defer { model.stopLive() }
        await model.liveListenTask?.value
        await model.liveRealtimeTask?.value
        try #require(transport.isConnected)

        // Listener emits bytes BEFORE its MainActor hop runs, then transition happens synchronously.
        listener.emit(.pcm16Audio(Data([1, 2]), sampleRate: 16_000))
        switch transition {
        case "pause":
            model.toggleLiveDrivePause()
            #expect(model.liveSession?.requiresDriveResume == true)
            listener.emit(.pcm16Audio(Data([7, 8]), sampleRate: 16_000))
            for _ in 0..<8 { await Task.yield() }
            listener.emit(.pcm16Audio(Data([9, 10]), sampleRate: 16_000))
            listener.emit(.final(segmentID: 42, text: "Open Safari", speechEndNanos: 100, transcribedNanos: 110))
            model.toggleLiveDrivePause()
            #expect(model.liveSession?.requiresDriveResume == false)
        case "mute":
            model.toggleLiveMute()
            model.toggleLiveMute()
        case "handover":
            model.pauseLiveForHandOver()
            model.resumeLiveAfterHandOver()
        default:
            model.stopLive()
        }
        for _ in 0..<8 { await Task.yield() }
        #expect(transport.audioChunks.isEmpty)
        #expect(launcher.launchHistory.isEmpty)

        // Fresh audio after resuming still reaches the connected transport.
        if transition == "mute" || transition == "pause" {
            listener.emit(.pcm16Audio(Data([3, 4]), sampleRate: 16_000))
            await eventually { transport.audioChunks == [Data([3, 4])] }
            #expect(transport.audioChunks == [Data([3, 4])])
        }
        // After handover: remote audio permission expired and transport is disconnected!
        if transition == "handover" {
            #expect(!transport.isConnected)
            #expect(model.liveSession?.permissions.allowRemoteRealtimeAudio == false)
            listener.emit(.pcm16Audio(Data([5, 6]), sampleRate: 16_000))
            for _ in 0..<6 { await Task.yield() }
            #expect(transport.audioChunks.isEmpty)
        }
    }

    @Test(arguments: ["stop", "mute", "close", "normal"])
    func queuedVoiceCommandStampedAtOriginRejectedOnStopMuteAndCloseThenAcceptsFreshCommand(_ transition: String) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let listener = FakeLiveListener()
        let launcher = FakeAppLauncher()
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        model.makeLiveListener = { listener }
        model.liveAppLauncher = launcher
        model.setComputerUse(true)
        let id = try #require(model.agents.first?.id)
        model.startLive(for: id, permissions: LivePermissions(allowLocalAppLaunch: true))
        defer { model.stopLive() }
        await model.liveListenTask?.value

        let now = DispatchTime.now().uptimeNanoseconds
        listener.emit(.final(segmentID: 1, text: "Abre Safari", speechEndNanos: now, transcribedNanos: now))
        switch transition {
        case "stop":
            model.stopLiveTask()
        case "mute":
            model.toggleLiveMute()
            model.toggleLiveMute()
        case "close":
            model.stopLive()
        default:
            break
        }
        if transition == "normal" {
            await eventually { launcher.launchHistory == ["com.apple.Safari"] }
            #expect(launcher.launchHistory.count == 1)
        } else {
            for _ in 0..<8 { await Task.yield() }
            #expect(launcher.launchHistory.isEmpty)
        }

        // First legitimate command spoken AFTER stopLiveTask or mute->unmute MUST still work.
        if transition == "stop" || transition == "mute" {
            let later = DispatchTime.now().uptimeNanoseconds
            listener.emit(.final(segmentID: 2, text: "Abre TextEdit", speechEndNanos: later, transcribedNanos: later))
            await eventually { launcher.launchHistory == ["com.apple.TextEdit"] }
            #expect(launcher.launchHistory == ["com.apple.TextEdit"])
        }
    }

    @Test func segmenterDoesNotReplayCommittedUtteranceAfterMuteWhilePreservingDeliberateRepeats() {
        // 1. Committed utterance before mute MUST NOT replay when the same cumulative recognition
        //    task later delivers isFinal = true after unmute.
        var s = LiveSpeechSegmenter()
        let text = "Abre Safari"
        _ = s.ingestRecognizerTranscript(fullText: text, isFinal: false, nowNanos: 1_000_000_000)
        let first = s.checkEndpointing(nowNanos: 1_600_000_000, pauseSeconds: 0.45, currentFullText: text)
        #expect(first != nil)
        s.muted = true
        s.resetForMuteOrPause()
        s.muted = false
        let late = s.ingestRecognizerTranscript(fullText: text, isFinal: true, nowNanos: 1_800_000_000)
        #expect(late.isEmpty)

        // 2. Deliberate second identical command AFTER the cumulative task closes or renews MUST dispatch.
        let second = s.ingestRecognizerTranscript(fullText: text, isFinal: true, nowNanos: 2_500_000_000)
        guard case let .final(seg2, text2, _, _) = second.first else {
            Issue.record("Expected deliberate second identical utterance after final close to dispatch")
            return
        }
        #expect(text2 == text)
        #expect(seg2 > 1)

        // 3. Deliberate consecutive identical command within the SAME cumulative task also dispatches.
        var s2 = LiveSpeechSegmenter()
        _ = s2.ingestRecognizerTranscript(fullText: "Abre Safari", isFinal: false, nowNanos: 1_000_000_000)
        #expect(s2.checkEndpointing(nowNanos: 1_600_000_000, pauseSeconds: 0.45, currentFullText: "Abre Safari") != nil)
        s2.muted = true
        s2.resetForMuteOrPause()
        s2.muted = false
        let repeatInSameTask = s2.ingestRecognizerTranscript(fullText: "Abre Safari Abre Safari", isFinal: true, nowNanos: 2_200_000_000)
        #expect(repeatInSameTask.count == 1)
    }

    @Test func handOverExpiresAllSensitiveLivePermissionsAndStartDuringHandOverGrantsNone() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }

        final class DisconnectCheckTransport: LiveRealtimeTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var _connected = false
            private var _connectCalls = 0
            private var _audioChunks: [Data] = []
            var isConnected: Bool { lock.withLock { _connected } }
            var connectCalls: Int { lock.withLock { _connectCalls } }
            var audioChunks: [Data] { lock.withLock { _audioChunks } }

            func connect(
                endpointHost: String, model: String, apiKey: String, instructions: String,
                enableAudioInput: Bool, enableVisionFrames: Bool,
                onEvent: @escaping @Sendable (LiveRealtimeEvent) -> Void
            ) async throws {
                lock.withLock {
                    _connectCalls += 1
                    _connected = true
                }
                onEvent(.connected)
            }
            func sendUserText(_ text: String) async throws {}
            func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async throws {
                lock.withLock { _audioChunks.append(pcmData) }
            }
            func sendVisionFrameJPEG(_ jpegData: Data) async throws {}
            func sendToolResult(callID: String, name: String, output: String) async throws {}
            func cancelActiveResponse() async {}
            func disconnect() { lock.withLock { _connected = false } }
        }

        let listener = FakeLiveListener()
        let launcher = FakeAppLauncher()
        let transport1 = DisconnectCheckTransport()
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        model.makeLiveListener = { listener }
        model.liveAppLauncher = launcher
        model.makeLiveRealtimeTransport = { _ in transport1 }
        var config = try #require(model.providers.first)
        config.baseURL = URL(string: "https://generativelanguage.googleapis.com/v1beta/openai")!
        model.updateProvider(config)
        var lead = try #require(model.agents.first)
        lead.providerID = config.id
        model.updateAgent(lead)
        model.setComputerUse(true)

        // 1. Live starts with ALL sensitive opt-ins enabled; another teammate runs real handOver.
        model.startLive(
            for: lead.id,
            permissions: LivePermissions(
                allowLocalAppLaunch: true,
                allowLocalURLOpen: true,
                allowSessionSafeDesktop: true,
                allowRemoteRealtimeAudio: true
            )
        )
        await model.liveListenTask?.value
        await model.liveRealtimeTask?.value
        try #require(transport1.isConnected)

        let other = model.addAgent()
        let t = Task { await model.handOver("Notes", task: "Private", generation: 0, mode: nil, as: other) }
        await eventually { model.pendingApproval(of: other.id) != nil }
        let card = try #require(model.pendingApproval(of: other.id))
        model.resolveApproval(card.id, approve: true)
        _ = await t.value

        let perms = try #require(model.liveSession?.permissions)
        #expect(!perms.allowSessionSafeDesktop)
        #expect(!perms.allowLocalAppLaunch)
        #expect(!perms.allowLocalURLOpen)
        #expect(!perms.allowRemoteRealtimeAudio)
        #expect(!perms.allowLiveVisionFrames)
        #expect(!transport1.isConnected)

        // Neither local app launch nor remote audio can run after handover without re-authorizing.
        model.submitLiveUtterance("Abre Safari")
        await model.liveLocalActionTask?.value
        listener.emit(.pcm16Audio(Data([9, 9]), sampleRate: 16_000))
        for _ in 0..<6 { await Task.yield() }
        #expect(launcher.launchHistory.isEmpty)
        #expect(transport1.audioChunks.isEmpty)
        model.stopLive()

        // 2. Starting Live DURING an active handover MUST NOT grant sensitive permissions or connect Realtime.
        let listener2 = FakeLiveListener()
        let transport2 = DisconnectCheckTransport()
        model.makeLiveListener = { listener2 }
        model.makeLiveRealtimeTransport = { _ in transport2 }
        let t2 = Task { await model.handOver("Notes", task: "Secret during start", generation: 0, mode: nil, as: other) }
        await eventually { model.pendingApproval(of: other.id) != nil }
        let card2 = try #require(model.pendingApproval(of: other.id))

        model.startLive(
            for: lead.id,
            permissions: LivePermissions(
                allowLocalAppLaunch: true,
                allowLocalURLOpen: true,
                allowSessionSafeDesktop: true,
                allowRemoteRealtimeAudio: true
            )
        )
        await model.liveListenTask?.value
        await model.liveRealtimeTask?.value
        #expect(model.liveSession?.micState == .pausedForHandOver)
        #expect(listener2.isMuted)
        #expect(transport2.connectCalls == 0)
        #expect(!transport2.isConnected)
        let permsDuring = try #require(model.liveSession?.permissions)
        #expect(!permsDuring.allowSessionSafeDesktop)
        #expect(!permsDuring.allowLocalAppLaunch)
        #expect(!permsDuring.allowLocalURLOpen)
        #expect(!permsDuring.allowRemoteRealtimeAudio)

        model.resolveApproval(card2.id, approve: true)
        _ = await t2.value
        #expect(model.liveSession?.micState == .listening)
        #expect(!transport2.isConnected)
        model.stopLive()
    }

    @Test func cancelledAudioDrainConsumerDoesNotClearNewerConsumer() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }

        final class TwoStageAudioTransport: LiveRealtimeTransport, @unchecked Sendable {
            private let lock = NSLock()
            private var _connected = false
            private var _sent: [Data] = []
            private var _continuations: [Data: CheckedContinuation<Void, Never>] = [:]

            var isConnected: Bool { lock.withLock { _connected } }
            var sent: [Data] { lock.withLock { _sent } }
            func isWaiting(for chunk: Data) -> Bool { lock.withLock { _continuations[chunk] != nil } }
            func release(_ chunk: Data) {
                let c = lock.withLock { _continuations.removeValue(forKey: chunk) }
                c?.resume()
            }

            func connect(
                endpointHost: String, model: String, apiKey: String, instructions: String,
                enableAudioInput: Bool, enableVisionFrames: Bool,
                onEvent: @escaping @Sendable (LiveRealtimeEvent) -> Void
            ) async throws {
                lock.withLock { _connected = true }
                onEvent(.connected)
            }
            func sendUserText(_ text: String) async throws {}
            func sendAudioPCM16(_ pcmData: Data, sampleRate: Int) async throws {
                let shouldHold = (pcmData == Data([0x01]) || pcmData == Data([0x02]))
                lock.withLock { _sent.append(pcmData) }
                if shouldHold {
                    await withCheckedContinuation { cont in
                        lock.withLock { _continuations[pcmData] = cont }
                    }
                }
            }
            func sendVisionFrameJPEG(_ jpegData: Data) async throws {}
            func sendToolResult(callID: String, name: String, output: String) async throws {}
            func cancelActiveResponse() async {}
            func disconnect() {
                let pending = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                    _connected = false
                    let values = Array(_continuations.values)
                    _continuations.removeAll()
                    return values
                }
                for c in pending { c.resume() }
            }
        }

        let listener = FakeLiveListener()
        let transport = TwoStageAudioTransport()
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed)
        model.makeLiveListener = { listener }
        model.makeLiveRealtimeTransport = { _ in transport }
        var config = try #require(model.providers.first)
        config.baseURL = URL(string: "https://generativelanguage.googleapis.com/v1beta/openai")!
        model.updateProvider(config)
        var lead = try #require(model.agents.first)
        lead.providerID = config.id
        model.updateAgent(lead)

        model.startLive(for: lead.id, permissions: LivePermissions(allowRemoteRealtimeAudio: true))
        defer { model.stopLive() }
        await model.liveListenTask?.value
        await model.liveRealtimeTask?.value
        try #require(transport.isConnected)

        // Consumer A starts and pauses on chunk 0x01.
        listener.emit(.pcm16Audio(Data([0x01]), sampleRate: 16_000))
        await eventually { transport.isWaiting(for: Data([0x01])) }

        // Mute cancels Consumer A; unmute resumes; Consumer B starts and pauses on chunk 0x02.
        model.toggleLiveMute()
        model.toggleLiveMute()
        listener.emit(.pcm16Audio(Data([0x02]), sampleRate: 16_000))
        await eventually { transport.isWaiting(for: Data([0x02])) }

        // Release cancelled Consumer A while Consumer B is still alive: A's defer MUST NOT clear B!
        transport.release(Data([0x01]))
        for _ in 0..<5 { await Task.yield() }

        // Enqueue chunk 0x03 while Consumer B is still running, then release Consumer B.
        listener.emit(.pcm16Audio(Data([0x03]), sampleRate: 16_000))
        transport.release(Data([0x02]))
        await eventually { transport.sent == [Data([0x01]), Data([0x02]), Data([0x03])] }
        #expect(transport.sent == [Data([0x01]), Data([0x02]), Data([0x03])])
    }
}
