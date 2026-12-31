// Renders the real window with the demo crew to a PNG, without screen-recording permission:
//   swift run MusterSnapshot out.png [--dark] [--size 1180x760] [--agent 0] [--draft "text"] [--reply] [--plan] [--computer] [--hand-over] [--vault [--cards]] [--login] [--hold] [--chat-apps]
import AppKit
import AVFoundation
import MusterCore
import MusterUI
import SwiftUI

// Liquid Glass is composed by the window server and never reaches a rendered image: snapshots
// draw the floating layer flat, as before macOS 26.
UserDefaults.standard.register(defaults: ["MusterFlatSurfaces": true])
// An image of the window leaves out the layers Core Animation moves, so pictures draw the faces
// instead; benches keep them live, to measure what the app does.
let benching = CommandLine.arguments.contains { $0.hasSuffix("-bench") }
UserDefaults.standard.register(defaults: ["MusterDrawnFaces": !benching])

/// Every provider looks connected, so screenshots show the crew rather than key notices.
struct NoSecrets: SecretStore {
    func secret(for key: String) -> String? { CommandLine.arguments.contains("--no-keys") ? nil : "sk-demo" }
    func setSecret(_ value: String?, for key: String) throws {}
    /// The snapshot has no Keychain prompt to wait for.
    var answersAtOnce: Bool { true }
}

let arguments = CommandLine.arguments
guard arguments.count > 1 else {
    FileHandle.standardError.write(Data("usage: MusterSnapshot out.png [--dark] [--size WxH] [--agent N]\n".utf8))
    exit(2)
}

func value(after flag: String) -> String? {
    guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

if arguments.contains("--live-bench") {
    let warmIterations = max(30, Int(value(after: "--iterations") ?? "") ?? 35)
    let fm = FileManager.default
    let benchRoot = fm.temporaryDirectory.appendingPathComponent("muster-live-bench-\(UUID().uuidString)")
    try fm.createDirectory(at: benchRoot, withIntermediateDirectories: true)

    // Helper: compile a minimal harmless native Cocoa app bundle with a regular activation policy
    // so NSWorkspace launches, activates, and reports it as frontmostApplication deterministically.
    func buildDisposableApp(name: String, bundleID: String) throws -> URL {
        let appURL = benchRoot.appendingPathComponent("\(name).app")
        let contents = appURL.appendingPathComponent("Contents")
        let macOSDir = contents.appendingPathComponent("MacOS")
        try fm.createDirectory(at: macOSDir, withIntermediateDirectories: true)

        let src = benchRoot.appendingPathComponent("\(name).swift")
        let code = """
        import AppKit
        final class BenchDelegate: NSObject, NSApplicationDelegate {
            var window: NSWindow?
            func applicationDidFinishLaunching(_ notification: Notification) {
                let w = NSWindow(
                    contentRect: NSRect(x: 40, y: 40, width: 180, height: 80),
                    styleMask: [.titled],
                    backing: .buffered,
                    defer: false
                )
                w.title = "\(name)"
                w.orderFrontRegardless()
                window = w
            }
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = BenchDelegate()
        app.delegate = delegate
        app.run()
        """
        try code.write(to: src, atomically: true, encoding: .utf8)

        let bin = macOSDir.appendingPathComponent(name)
        let compile = Process()
        compile.executableURL = URL(fileURLWithPath: "/usr/bin/swiftc")
        compile.arguments = [src.path, "-o", bin.path]
        try compile.run()
        compile.waitUntilExit()
        guard compile.terminationStatus == 0 else {
            throw NSError(domain: "MusterLiveBench", code: Int(compile.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "swiftc failed building \(name)"])
        }

        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleExecutable</key><string>\(name)</string>
            <key>CFBundleIdentifier</key><string>\(bundleID)</string>
            <key>CFBundleName</key><string>\(name)</string>
            <key>CFBundleDisplayName</key><string>\(name)</string>
            <key>CFBundlePackageType</key><string>APPL</string>
            <key>CFBundleVersion</key><string>1</string>
            <key>LSUIElement</key><false/>
        </dict>
        </plist>
        """
        try plist.write(to: contents.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)
        return appURL
    }

    let idA = "com.muster.bench.liveA.\(UUID().uuidString.prefix(6))"
    let idB = "com.muster.bench.liveB.\(UUID().uuidString.prefix(6))"
    let nameA = "MusterBenchAlpha"
    let nameB = "MusterBenchBeta"
    _ = try buildDisposableApp(name: nameA, bundleID: idA)
    _ = try buildDisposableApp(name: nameB, bundleID: idB)

    let tracker = LiveLatencyTracker(limit: 500)
    let launcher = WorkspaceAppLauncher(cacheTTL: 60, extraSearchDirectories: [benchRoot])

    var benchDone = false
    Task { @MainActor in
        defer {
            for bid in [idA, idB] {
                for running in NSRunningApplication.runningApplications(withBundleIdentifier: bid) {
                    if !running.terminate() { _ = running.forceTerminate() }
                }
            }
            try? fm.removeItem(at: benchRoot)
            benchDone = true
        }

        // 1. Real disposable .app NSWorkspace cold starts (both apps) + warm switches (N iterations).
        for coldName in [nameA, nameB] {
            let t0 = LiveLatencyTracker.monotonicNanos()
            let parsed = LiveCommandParser.parseFinal("Abre \(coldName)", hasActiveTask: false)
            let tDec = LiveLatencyTracker.monotonicNanos()
            let decMs = LiveLatencyTracker.millis(from: t0, to: tDec)
            if case let .openOrFocusApp(query, _) = parsed {
                let outcome = await launcher.openOrFocus(query: query, confirmTimeout: 3.0)
                let tEnd = LiveLatencyTracker.monotonicNanos()
                switch outcome {
                case let .opened(_, coldStart, confirmed, dispatchMs, confirmMs):
                    tracker.record(LiveLatencySample(
                        kind: .localOpenApp,
                        source: .disposableAppWorkspace,
                        coldStart: coldStart,
                        decisionMs: decMs,
                        dispatchMs: dispatchMs,
                        confirmationMs: confirmMs,
                        totalMs: LiveLatencyTracker.millis(from: t0, to: tEnd),
                        succeeded: confirmed
                    ))
                default:
                    tracker.record(LiveLatencySample(
                        kind: .localOpenApp,
                        source: .disposableAppWorkspace,
                        coldStart: true,
                        decisionMs: decMs,
                        totalMs: LiveLatencyTracker.millis(from: t0, to: tEnd),
                        succeeded: false,
                        errorKind: "coldLaunchFailed"
                    ))
                }
            }
        }

        for i in 0..<warmIterations {
            let target = (i % 2 == 0) ? nameA : nameB
            let utterance = (i % 2 == 0) ? "Vuelve a \(target)" : "Ahora abre \(target)"
            let t0 = LiveLatencyTracker.monotonicNanos()
            let parsed = LiveCommandParser.parseFinal(utterance, hasActiveTask: false)
            let tDec = LiveLatencyTracker.monotonicNanos()
            let decMs = LiveLatencyTracker.millis(from: t0, to: tDec)
            if case let .openOrFocusApp(query, isSwitch) = parsed {
                let outcome = await launcher.openOrFocus(query: query, confirmTimeout: 2.0)
                let tEnd = LiveLatencyTracker.monotonicNanos()
                switch outcome {
                case let .opened(_, coldStart, confirmed, dispatchMs, confirmMs):
                    tracker.record(LiveLatencySample(
                        kind: isSwitch ? .localSwitchApp : .localOpenApp,
                        source: .disposableAppWorkspace,
                        coldStart: coldStart,
                        decisionMs: decMs,
                        dispatchMs: dispatchMs,
                        confirmationMs: confirmMs,
                        totalMs: LiveLatencyTracker.millis(from: t0, to: tEnd),
                        succeeded: confirmed
                    ))
                default:
                    tracker.record(LiveLatencySample(
                        kind: isSwitch ? .localSwitchApp : .localOpenApp,
                        source: .disposableAppWorkspace,
                        coldStart: false,
                        decisionMs: decMs,
                        totalMs: LiveLatencyTracker.millis(from: t0, to: tEnd),
                        succeeded: false,
                        errorKind: "warmSwitchFailed"
                    ))
                }
            }
        }

        let cold = tracker.summary(source: .disposableAppWorkspace, coldStart: true)
        let warm = tracker.summary(source: .disposableAppWorkspace, coldStart: false)
        print(String(format: "live-bench [disposableAppWorkspace cold]: count=%d ok=%d err=%d min=%.1fms p50=%.1fms p95=%.1fms max=%.1fms decision=%.2fms dispatch=%.1fms confirm=%.1fms",
                     cold.count, cold.successCount, cold.errorCount, cold.minMs, cold.p50Ms, cold.p95Ms, cold.maxMs, cold.meanDecisionMs, cold.meanDispatchMs, cold.meanConfirmationMs))
        print(String(format: "live-bench [disposableAppWorkspace warm]: count=%d ok=%d err=%d min=%.1fms p50=%.1fms p95=%.1fms max=%.1fms decision=%.2fms dispatch=%.1fms confirm=%.1fms",
                     warm.count, warm.successCount, warm.errorCount, warm.minMs, warm.p50Ms, warm.p95Ms, warm.maxMs, warm.meanDecisionMs, warm.meanDispatchMs, warm.meanConfirmationMs))
        print("live-bench [note]: disposableAppWorkspace measures real macOS NSWorkspace launch/focus + parser decision; live microphone capture/endpointing is hardware-dependent and not simulated here.")
    }

    let deadline = Date().addingTimeInterval(60)
    while !benchDone && Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }
    exit(benchDone ? 0 : 1)
}

let output = URL(fileURLWithPath: arguments[1])
let dark = arguments.contains("--dark")
let showsMacCard = arguments.contains("--mac-card")
let showsPlan = arguments.contains("--plan")
var size = value(after: "--size")?.split(separator: "x").compactMap { Double($0) } ?? [1180, 760]
// Settings is one window with its list on the left, the same size for every page.
if ["--settings", "--daytona-settings", "--remote-settings", "--mac-apps", "--vault", "--chat-apps", "--google", "--connectors"].contains(where: arguments.contains), value(after: "--size") == nil {
    size = [780, 600]
}



if arguments.contains("--data"), value(after: "--size") == nil { size = [1180, 900] }
let agentIndex = value(after: "--agent").flatMap(Int.init) ?? 0

// A fixed clock, so the time labels in every snapshot read the same.
var components = DateComponents()
(components.year, components.month, components.day, components.hour, components.minute) = (2026, 11, 2, 18, 4)
let now = Calendar.autoupdatingCurrent.date(from: components)!

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

let directory = FileManager.default.temporaryDirectory.appendingPathComponent("muster-snapshot-\(UUID().uuidString)")
let store = StateStore(fileURL: directory.appendingPathComponent("state.json"))
var demo = AppState.demo(now: now)
if showsMacCard { demo.macApps = [.calendar] }
// A year of work behind the crew, for the profile's activity: busier on weekdays, quieter in
// August, with a few days off. Fixed, so the picture is the same on every run.
if arguments.contains("--profile") {
    demo.userName = "Marta Ruiz"
    demo.userAbout = "Runs a small holiday-rental business from Málaga. Prefers short answers and totals in euros."
    var seed: UInt64 = 7
    func roll(_ bound: Int) -> Int {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((seed >> 33) % UInt64(bound))
    }
    let calendar = Calendar.autoupdatingCurrent
    for index in demo.conversations.indices {
        var older: [ChatMessage] = []
        for back in stride(from: 364, through: 1, by: -1) {
            let day = calendar.date(byAdding: .day, value: -back, to: calendar.startOfDay(for: now))!
            let weekday = calendar.component(.weekday, from: day)
            let month = calendar.component(.month, from: day)
            let weekend = weekday == 1 || weekday == 7
            guard roll(10) > (weekend ? 6 : month == 8 ? 5 : 1) else { continue }
            for minute in 0..<(1 + roll(weekend ? 3 : 7)) {
                older.append(ChatMessage(role: .assistant, content: "·", createdAt: day.addingTimeInterval(Double(36_000 + minute * 600))))
            }
        }
        demo.conversations[index].messages.insert(contentsOf: older, at: 0)
    }
}
// Fleet holds its work, so the chain shows an answer waiting for the person.
if arguments.contains("--hold"), let index = demo.agents.firstIndex(where: { $0.name == "Fleet" }) {
    demo.agents[index].holdsWork = true
}
// Fleet's Monday answer ends with a question only the person can answer (ADR 0054).
if arguments.contains("--outcome"), let fleet = demo.agents.first(where: { $0.name == "Fleet" }),
   let lead = demo.agents.first {
    demo.updateConversation(for: lead.id) { conversation in
        guard let row = conversation.messages.lastIndex(where: { $0.handoff?.teammateID == fleet.id }) else { return }
        conversation.messages[row].handoff?.reply = "Logística Sur still bounces. A reminder is drafted."
        conversation.messages[row].handoff?.outcome = HandoffOutcome(
            .needsDecision, detail: "Send Logística Sur's reminder now, or wait for Monday's retry?"
        )
    }
}
let showsVoice = arguments.contains("--voice")
let showsData = arguments.contains("--data")
if showsData, let lead = demo.agents.first {
    demo.updateConversation(for: lead.id) { conversation in
        conversation.messages = [ChatMessage(role: .user, content: "How does the week look?", createdAt: now)]
        conversation.messages.append(ChatMessage(
            role: .assistant, content: "", createdAt: now,
            table: DataTable(
                title: "Open invoices",
                columns: ["Client", "Amount"],
                rows: [["Northwind", "€1,200"], ["Villa Olivar", "€640"]],
                actionLabel: "Draft a reminder", actionKind: "draft"
            )
        ))
        conversation.messages.append(ChatMessage(
            role: .assistant, content: "", createdAt: now,
            chart: DataChart(
                title: "Arrivals this week", kind: .bar,
                points: [
                    .init(label: "Mon", value: 2), .init(label: "Tue", value: 5),
                    .init(label: "Wed", value: 3), .init(label: "Thu", value: 4),
                ]
            )
        ))
        conversation.messages.append(ChatMessage(
            role: .assistant, content: "", createdAt: now,
            document: WorkDocument(
                title: "Weekly brief", path: "notes/weekly-brief.md",
                preview: "Three check-ins today. One thing needs you: a cleaner for Villa Olivar."
            )
        ))
    }
}
// The plan card sits in the Lead's demo chat, in the turn where the crew is asked about Monday.
// --plan keeps just that turn: the ask, the three handoffs (one folded row), the card and the reply.
if showsPlan, let lead = demo.agents.first {
    demo.updateConversation(for: lead.id) { conversation in
        conversation.messages = Array(conversation.messages.suffix(6))
    }
}
if showsVoice, let lead = demo.agents.first {
    demo.updateConversation(for: lead.id) { conversation in
        conversation.messages.append(ChatMessage(
            role: .assistant, content: "", createdAt: now,
            voiceNote: VoiceNote(text: "Three check-ins today. Lucía is at both flats at 11. One thing needs you: a cleaner for Villa Olivar.")
        ))
    }
}
if arguments.contains("--file"), let lead = demo.agents.first {
    demo.updateConversation(for: lead.id) { conversation in
        conversation.messages.append(ChatMessage(role: .user, content: "track what changed in competitor pricing this week", createdAt: now))
        conversation.messages.append(ChatMessage(role: .assistant, content: "", createdAt: now,
            activity: Activity(kind: .write, subject: "competitor-brief.md", status: .done)))
        conversation.messages.append(ChatMessage(role: .assistant, content: "Two competitors raised their team plans by 5 € a seat. The sources and the full table are in the brief.", createdAt: now))
    }
}
// --long N: N older messages in the Lead's chat, for long-conversation performance.
if let count = value(after: "--long").flatMap(Int.init), let lead = demo.agents.first {
    demo.updateConversation(for: lead.id) { conversation in
        let older = (0..<count).map { index in
            ChatMessage(
                role: index.isMultiple(of: 2) ? .user : .assistant,
                content: index.isMultiple(of: 2) ? "and what about item \(index)?" : "**Item \(index)**: @Rentals has it, @Fleet checks the van.\n\n- one\n- two",
                createdAt: now.addingTimeInterval(Double(index - count) * 120)
            )
        }
        conversation.messages.insert(contentsOf: older, at: 0)
    }
}
// --pinned: the Lead pinned above the folders, Crypto hidden.
if arguments.contains("--pinned") {
    demo.agents[0].isPinned = true
    if let crypto = demo.agents.firstIndex(where: { $0.name == "Crypto" }) { demo.agents[crypto].isHidden = true }
}
// --rich: a reply with headings, inline code, task list, framed table, highlighted code and callout.
if arguments.contains("--rich"), let lead = demo.agents.first {
    demo.updateConversation(for: lead.id) { conversation in
        conversation.messages = [
            ChatMessage(role: .user, content: "summarize the release prep for `Muster`", createdAt: now),
            ChatMessage(role: .assistant, content: """
            ## Release checklist

            - [x] Verify `swift build` with zero warnings
            - [x] Run `./scripts/test.sh` across the full suite
            - [ ] Push to the public GitHub repo

            > [!TIP]
            > Run `./scripts/dev.sh` while tweaking views so `build/Muster.app` reloads on save.

            | Target | Role | Status |
            |---|---|---:|
            | `MusterCore` | Domain & providers | 100% |
            | `MusterUI` | Native SwiftUI | 100% |

            ```swift
            // Dedicated cloud computer per teammate
            func setupComputer(for agent: Agent) async {
                let platform: DaytonaPlatform = .linux
                await model.requestDaytonaComputer(for: agent.id, platform: platform)
            }
            ```
            """, createdAt: now),
        ]
    }
}
// --table: a reply with a table of long paths and sentences, then one with many columns.
// --table-reader: the first one, opened in its sheet.
let longTable = (
    header: ["File:line", "Text", "Fix"],
    rows: [
        ["src/app/terms/page.tsx:74", "“Lets you use the travel companion while the trip lasts”", "Reword"],
        ["src/app/legal/dpa/page.tsx:97", "“…managed by the assistant on behalf of the property”", "Reword"],
        ["src/content/changelog/2026-09-07-payments-documents-access.tsx:28", "“The companion now answers with the documents you upload, and says which one it read”", "Keep"],
        ["backend/app/routers/telegram.py:462", "“👋 Hi, I am your travel companion”", "Reword"],
        ["backend/app/rag/document_judgments.py:121", "“The document does not say”", "Keep"],
    ]
)
if arguments.contains("--table"), let lead = demo.agents.first {
    let wide = TableExport.markdown(
        header: ["Villa", "Town", "Guests", "Rooms", "Night", "Cleaning", "Deposit", "Check-in", "Check-out", "Contact", "Notes"],
        rows: [["Olivar", "Deià", "8", "4", "€420", "€90", "€500", "16:00", "11:00", "Lucía Ferrer", "The gate code changes every Monday"],
               ["Pinar", "Sóller", "6", "3", "€310", "€70", "€400", "15:00", "10:00", "Marc Vidal", "Parking for two cars"]]
    )
    demo.updateConversation(for: lead.id) { conversation in
        conversation.messages = [
            ChatMessage(role: .user, content: "where do we still say travel companion?", createdAt: now),
            ChatMessage(role: .assistant, content: "**5 texts** left in 5 files.\n\n" + TableExport.markdown(header: longTable.header, rows: longTable.rows), createdAt: now),
            ChatMessage(role: .assistant, content: wide, createdAt: now),
        ]
    }
}
// --linked-table: a long answer whose table names a file, as a link, in every row.
if arguments.contains("--linked-table"), let lead = demo.agents.first {
    let rows = (1...11).map { row in
        ["[src/content/changelog/2026-09-07-payments-\(row).tsx](https://example.com/\(row)):\(row * 7)",
         "“Lets you set up a travel companion with artificial intelligence that answers guests through a link, QR or widget \(row)”",
         "“Lets you set up an AI agent that answers guests through a link, QR or widget \(row)”"]
    }
    let list = (1...6).map { "- [`src/lib/property\($0).ts`](https://example.com/l\($0)):9: the pattern that knows the old greeting, kept so saved data still reads." }.joined(separator: "\n")
    demo.updateConversation(for: lead.id) { conversation in
        conversation.messages = (1...3).flatMap { _ in [
            ChatMessage(role: .user, content: "where do we still say travel companion?", createdAt: now),
            ChatMessage(role: .assistant, content: "**11 texts** left in 7 files.\n\n" + TableExport.markdown(header: ["File:line", "Text", "Fix"], rows: rows) + "\n\n**These stay:**\n\n" + list + "\n\nNo test fixes them. Shall I apply the 11 as they are?", createdAt: now),
        ] }
    }
}
// --tools [--open]: searches, a file and calls to GitHub, one of them failed; --open unfolds them.
if arguments.contains("--tools"), let lead = demo.agents.first {
    let github = demo.connectors.first { $0.templateID == "github" }?.name ?? "GitHub"
    let step = { (activity: Activity) in ChatMessage(role: .assistant, content: "", createdAt: now, activity: activity) }
    let asked = #"{"owner":"fabrica","repo":"fleet","state":"open","perPage":50}"#
    demo.updateConversation(for: lead.id) { conversation in
        conversation.messages = [
            ChatMessage(role: .user, content: "what is open in the repo?", createdAt: now),
            step(Activity(kind: .search, subject: #"Load more|PICKER_MAX|max-h-72|property_ids|coverage\?ids"#, status: .done)),
            step(Activity(kind: .search, subject: "to_thread|AsyncClient", status: .done)),
            step(Activity(kind: .read, subject: "app/public_images.py", status: .done)),
            step(Activity(kind: .command, subject: "git log --oneline --since=2026-12-18", status: .done, output: "9a4c81e Retry SEPA")),
            step(Activity(kind: .connector, subject: "search_pull_requests", status: .done,
                          output: #"{"total_count":5,"items":[{"number":228,"title":"CI: test everything since the last green","state":"closed"},{"number":227,"title":"Retry SEPA with backoff","state":"closed"},{"number":226,"title":"Remind late payers","state":"open"}]}"#,
                          app: github, arguments: #"{"perPage":30,"query":"repo:fabrica/fleet is:pr created:>=2026-12-18"}"#)),
            step(Activity(kind: .connector, subject: "list_pull_requests", status: .failed,
                          output: "validating /properties/state: enum: OPEN does not equal any of: [open closed all]", app: github, arguments: asked)),
            step(Activity(kind: .connector, subject: "list_pull_requests", status: .done, output: "[]", app: github, arguments: asked)),
            step(Activity(kind: .connector, subject: "merge_pull_request", status: .failed,
                          output: "Pull request #226 is not mergeable: 1 review is still required by the branch rules", app: github, arguments: asked)),
            step(Activity(kind: .schedule, subject: "Chase late payers", status: .done, output: "Weekdays at 9:00")),
            ChatMessage(role: .assistant, content: "One pull request is open: **#226**, the reminder for late payers.", createdAt: now),
        ]
    }
}
// --attention: Waiting badges and labels populated across Lead (needs decision), Rentals (approval), and Inbox (choice).
if arguments.contains("--ship-pr"), let fleet = demo.agents.first(where: { $0.name == "Fleet" }),
   let rentals = demo.agents.first(where: { $0.name == "Rentals" }) {
    demo.updateConversation(for: fleet.id) { conversation in
        conversation.messages.append(contentsOf: [
            ChatMessage(
                role: .assistant, content: "", createdAt: now.addingTimeInterval(-360),
                handoff: Handoff(
                    teammateID: rentals.id,
                    request: "Did the Villa Olivar invoice clear?",
                    reply: "Cleared this morning — transfer ref #4081 is settled."
                )
            ),
            ChatMessage(
                role: .assistant, content: "", createdAt: now.addingTimeInterval(-240),
                choice: Choice(
                    id: "retry-window",
                    question: "Which retry schedule for SEPA?",
                    options: ["3 tries, 2 s apart", "5 tries, exponential"],
                    picked: [0],
                    status: .answered
                )
            ),
            ChatMessage(
                role: .assistant, content: "", createdAt: now.addingTimeInterval(-180),
                shipPR: ShipPR(
                    repo: "fabrica/fleet",
                    number: 241,
                    title: "Add exponential backoff for SEPA retries",
                    sha: "9a4c81e",
                    status: .shipped
                )
            ),
            ChatMessage(
                role: .assistant, content: "", createdAt: now.addingTimeInterval(-60),
                shipPR: ShipPR(
                    repo: "fabrica/fleet",
                    number: 244,
                    title: "Remind Logística Sur before the next SEPA run",
                    summary: "Sends the drafted reminder once the overnight retry bounces again.",
                    sha: "e41b7d2",
                    status: .pending
                )
            ),
        ])
    }
}
if arguments.contains("--attention") {
    if let fleet = demo.agents.first(where: { $0.name == "Fleet" }), let lead = demo.agents.first {
        demo.updateConversation(for: lead.id) { conversation in
            guard let row = conversation.messages.lastIndex(where: { $0.handoff?.teammateID == fleet.id }) else { return }
            conversation.messages[row].handoff?.reply = "Logística Sur still bounces. A reminder is drafted."
            conversation.messages[row].handoff?.outcome = HandoffOutcome(
                .needsDecision, detail: "Send Logística Sur's reminder now, or wait for Monday's retry?"
            )
        }
    }
}
// --computer-ready: Lead has Daytona enabled so the Computer panel shows Linux/macOS setup cards.
if arguments.contains("--computer-ready"), !demo.agents.isEmpty {
    demo.agents[0].daytonaEnabled = true
}
// --computer-assigned: Lead has a running Linux cloud computer assigned (for panel and settings).
if arguments.contains("--computer-assigned"), !demo.agents.isEmpty {
    demo.agents[0].daytonaEnabled = true
    demo.daytonaComputers = [
        DaytonaComputer(
            sandboxID: "sbx-lead-01",
            agentID: demo.agents[0].id,
            name: "Lead computer",
            platform: .linux,
            status: "running",
            regionID: "earth",
            apiBaseURL: DaytonaClient.linuxBaseURL,
            toolboxURL: URL(string: "https://toolbox.daytona.invalid/api")!,
            createdAt: now.addingTimeInterval(-900)
        )
    ]
}
// --html: a reply with a page in it, previewed in place.
if arguments.contains("--harness"), let lead = demo.agents.first {
    demo.updateConversation(for: lead.id) { conversation in
        let patch = """
        @@ -12,4 +12,5 @@ func plan() {
         let queue = Queue()
        -queue.submit(job)
        +guard !queue.contains(job) else { return }
        +queue.submit(job, priority: .normal)
         }
        """
        let output = (1...48).map { "Checking module \($0)" }.joined(separator: "\n")
        var command = Activity(kind: .command, subject: "swift test --filter QueueTests", status: .failed,
                               output: output + "\nQueueTests.swift:23: error: expected one scheduled job")
        command.commandExitCode = 1
        conversation.messages.append(ChatMessage(role: .assistant, content: "", createdAt: now, activity: command))
        conversation.messages.append(ChatMessage(role: .assistant, content: "", createdAt: now, activity:
            Activity(kind: .edit, subject: "Sources/Queue.swift", status: .done, output: patch)))
        conversation.messages.append(ChatMessage(role: .assistant, content: """
        The queue now skips duplicate jobs. Here’s the regression test.

        ```swift
        func testDuplicateJobs() {
            let queue = Queue()
            let job = Job(name: "Render")
            queue.submit(job)
            queue.submit(job)
            XCTAssertEqual(queue.count, 1)
        }
        ```
        """, createdAt: now))
    }
}
if arguments.contains("--drive-history"), let lead = demo.agents.first {
    let app = "Google Chrome"
    let read = Activity(kind: .lookAt, subject: app, status: .done,
        output: "window “Search results”\n group “Search results”\n toolbar [e1]\n button “Back” [e2]", app: app,
        desktopConsent: DesktopConsentDetail(purpose: .readWindow, appName: app,
            windowTitle: "Stays in Málaga - Google Chrome", documentIdentity: "https://example.org/search?q=malaga&tracking=long-identifier&dates=17-20&locale=en&source=search",
            scopeSummary: "Accessibility text & controls", durationSummary: "This Live session"))
    let click = Activity(kind: .operate, subject: "Click link “Stays in Málaga https://example.org/search”",
                         status: .done, output: "Completed Drive action: Click link (3 events).", app: app)
    let failed = Activity(kind: .operate, subject: "Click button “Search”", status: .failed,
                          output: "The date picker is still open.", app: app)
    demo.updateConversation(for: lead.id) { conversation in
        conversation.messages.append(ChatMessage(role: .user, content: "Check stays in Málaga", createdAt: now))
        for activity in [read, click, read, click, failed, read, click] {
            conversation.messages.append(ChatMessage(role: .assistant, content: "", createdAt: now, activity: activity))
        }
    }
}
if arguments.contains("--renders"), let lead = demo.agents.first {
    demo.updateConversation(for: lead.id) { conversation in
        conversation.messages.append(ChatMessage(role: .assistant, content: """
        ## Campaign results
        The short cut drew the most views.

        | Version | Views | Completion |
        | --- | --- | --- |
        | Trailer | 8,200 | 64% |
        | Short cut | 12,450 | 81% |
        | Interview | 980 | 72% |

        ```swift
        let ranked = clips.sorted { $0.views > $1.views }
        for clip in ranked {
            print(clip.title)
        }
        ```
        """, createdAt: now))
    }
}
// --studio folder: pictures and videos a teammate made, from the files in that folder; with
// --approval, the card that asks before making one.
let studio = value(after: "--studio").map { URL(fileURLWithPath: $0) }
let studioFiles = studio.map { ((try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted() } ?? []
if studio != nil, let lead = demo.agents.first {
    demo.updateConversation(for: lead.id) { conversation in
        conversation.messages = [ChatMessage(role: .user, content: "make the hero for the summer launch, then cut the reel", createdAt: now)]
        for (index, name) in studioFiles.enumerated() {
            if index == 0 {
                var made = Activity(kind: .picture, subject: "Villa Olivar at golden hour, pool in front, warm light, 35 mm", status: .done, app: "Nano Banana 3")
                made.files = ["media/\(name)"]
                conversation.messages.append(ChatMessage(role: .assistant, content: "", createdAt: now, activity: made))
            } else {
                conversation.messages.append(ChatMessage(role: .assistant, content: "![\(name)](media/\(name))", createdAt: now))
            }
        }
        conversation.loadedTools = ["make_image"]
    }
}
if arguments.contains("--media"), let lead = demo.agents.first {
    demo.updateConversation(for: lead.id) { conversation in
        conversation.messages.append(ChatMessage(role: .assistant, content: """
        ![Opening frame](https://example.invalid/frame.png)

        [Launch reel](https://example.invalid/reel.mp4)
        """, createdAt: now))
    }
}
if arguments.contains("--html"), let lead = demo.agents.first {
    demo.updateConversation(for: lead.id) { conversation in
        conversation.messages.append(ChatMessage(role: .user, content: "show me the welcome banner before it goes out", createdAt: now))
        conversation.messages.append(ChatMessage(role: .assistant, content: """
        Here is the banner for Villa Olivar's arrivals page:

        ```html
        <div style="font-family:-apple-system;padding:28px;border-radius:16px;color:white;background:linear-gradient(120deg,#3f7d6e,#7fb7a4)">
          <div style="letter-spacing:.2em;font-size:12px;opacity:.8">WELCOME WEEK</div>
          <h1 style="margin:8px 0 4px;font-size:30px">Villa Olivar is ready for you</h1>
          <p style="margin:0;opacity:.9">Check-in from 15:00 · the pool opens at 9</p>
        </div>
        ```
        """, createdAt: now))
    }
}
// --jobs: a coding teammate with a dev server running, a test run that finished and a watcher
// the person stopped; with --panel, its Jobs section too.
let showsJobs = arguments.contains("--jobs")
// --restore: an edit card and a written file, each with Restore, and the line a Restore leaves.
let showsRestore = arguments.contains("--restore")
// --timeline: Lead looks through its files, asks Fleet, and answers; the sheet lays it out.
let showsTimeline = arguments.contains("--timeline")
let editing = EditingProvider()
if showsJobs {
    let agentID = demo.agents[min(agentIndex, demo.agents.count - 1)].id
    func job(_ command: String, _ id: String, _ status: Activity.Status, ending: String? = nil, output: String? = nil, line: Bool = false) -> Activity {
        var activity = Activity(kind: .command, subject: command, reason: "To try the site while I work", status: status, output: output, jobID: id)
        activity.jobEnding = ending
        activity.jobLine = line ? true : nil
        return activity
    }
    demo.updateConversation(for: agentID) { conversation in
        conversation.messages = [
            ChatMessage(role: .user, content: "Run the whole suite and keep the watcher going while you fix the booking form.", createdAt: now),
            ChatMessage(role: .assistant, content: "", createdAt: now, activity: job(
                "make test", "j-81c0", .done, ending: "Finished · exit 0",
                output: "PASS booking\nPASS pricing\nTests: 48 passed, 48 total"
            )),
            ChatMessage(role: .assistant, content: "", createdAt: now, activity: job(
                "make watch", "j-c7d1", .done, ending: "Stopped by you", output: "watching src/ for changes…"
            )),
            ChatMessage(role: .assistant, content: "All 48 tests pass. The form now keeps the dates when the price changes.", createdAt: now),
            ChatMessage(role: .assistant, content: "", createdAt: now, activity: job("make test", "j-81c0", .done, ending: "Finished · exit 0", line: true)),
        ]
    }
}
// --commands: a teammate that ran a long run of commands before it answered, then a question
// after it; the commands fold into one line.
if arguments.contains("--commands") {
    let agentID = demo.agents[min(agentIndex, demo.agents.count - 1)].id
    let commands = [
        "cd ~/Developer/site && ls src/app", "grep -rn \"hero\" src/app", "cat src/app/page.tsx",
        "grep -rn \"testimonial\" src", "sed -n 1,80p src/components/Pricing.tsx", "ls content/blog | wc -l",
        "grep -rn \"<h1\" src/app", "cat src/app/layout.tsx",
    ]
    demo.updateConversation(for: agentID) { conversation in
        conversation.messages = [ChatMessage(role: .user, content: "Keep looking around and tell me what you think.", createdAt: now)]
            // Three passes over the site: a run as long as a real one, taller than the window open.
            + (commands + commands + commands).map {
                ChatMessage(role: .assistant, content: "", createdAt: now, activity: Activity(kind: .command, subject: $0, status: .done, output: "…"))
            }
            + [
                ChatMessage(role: .assistant, content: "Four more things, and one matters more than the headline: there is no proof anywhere on the home page.", createdAt: now),
                ChatMessage(role: .user, content: "And the pricing page?", createdAt: now),
                ChatMessage(role: .assistant, content: """
                It says the same thing three times. The plans differ only in seats; the trial length \
                is in the footer and nowhere near the button. Put the 7 days next to the price, and \
                cut the comparison table to the three rows people ask about.
                """, createdAt: now),
            ]
    }
}
// --context: a conversation whose context is filling: a cleared-results line, a compaction the
// person made, and the warning over the field; with --panel, the percentage.
let showsContext = arguments.contains("--context")
if showsContext {
    let agentID = demo.agents[min(agentIndex, demo.agents.count - 1)].id
    demo.updateConversation(for: agentID) { conversation in
        conversation.messages.append(ChatMessage(role: .assistant, content: "", createdAt: now, contextNote: ContextNote(
            kind: .rewritten, count: 38,
            summary: "[The person] Plan the offsite transport / and the villa\n[Files] offsite/plan.md"
        )))
        conversation.messages.append(ChatMessage(role: .user, content: "Now compare the three villas on price per night.", createdAt: now))
        conversation.messages.append(ChatMessage(role: .assistant, content: "", createdAt: now, contextNote: ContextNote(kind: .cleared, count: 6)))
    }
}
// --room-memory: a teammate saves something in the room, longer than its line.
if arguments.contains("--room-memory"), let index = demo.rooms.indices.first, let lead = demo.agents.first {
    demo.rooms[index].messages.append(ChatMessage(role: .assistant, content: "Noted, two options from now on.", author: lead.id))
    demo.rooms[index].messages.append(ChatMessage(role: .assistant, content: "", author: lead.id, activity: Activity(
        kind: .remember, subject: "Marta picks venues herself: bring two options with the price per night and what is left of the budget, never more than two, and never book first.",
        status: .done, output: "Shared with the crew"
    )))
}
// --mention-you: a teammate names the person in the room, marked as theirs.
if arguments.contains("--mention-you"), let index = demo.rooms.indices.first, let lead = demo.agents.first {
    demo.userName = "Marta Ruiz"
    demo.rooms[index].messages.append(ChatMessage(
        role: .assistant, content: "@Marta Ruiz @Rentals the villa is booked for Friday, as in [the contract](https://example.com/contract); I need your yes on the deposit.",
        createdAt: now, author: lead.id
    ))
}
// --sent-draft: Inbox's email already sent, with nothing on cc, as a sent card reads. The chat ends
// there, so the card is in view.
if arguments.contains("--sent-draft"), let inbox = demo.agents.first(where: { $0.name == "Inbox" }) {
    demo.updateConversation(for: inbox.id) { conversation in
        guard let index = conversation.messages.firstIndex(where: { $0.draft != nil }) else { return }
        conversation.messages[index].draft?.status = .sent
        conversation.messages[index].draft?.sentFrom = "contacto@villaolivar.es"
        conversation.messages[index].draft?.cc = []
        let sentAt = conversation.messages[index].createdAt
        conversation.messages.removeSubrange((index + 1)...)
        conversation.messages.append(ChatMessage(
            role: .assistant, content: "Sent from contacto@villaolivar.es after your click. I'll tell you when Transportes Ruiz replies.",
            createdAt: sentAt.addingTimeInterval(20)
        ))
    }
}
// --accounts: the person's Google account and a parent's, both signed in, the parent's read by Inbox.
if arguments.contains("--accounts") {
    let all = GoogleApp.allCases.flatMap(\.scopes)
    let dad = GoogleAccount(label: "Dad", email: "antonio.ruiz@example.com", scopes: all, apps: [.gmail, .calendar])
    demo.google = GoogleLink(clientID: "1234-demo.apps.googleusercontent.com", accounts: [
        GoogleAccount(email: "marta@villaolivar.es", scopes: all, apps: [.gmail, .calendar, .drive, .sheets]), dad,
    ])
    if let inbox = demo.agents.firstIndex(where: { $0.name == "Inbox" }) { demo.agents[inbox].googleAccountID = dad.id }
}
if (arguments.contains("--computer") && !arguments.contains("--island") && !arguments.contains("--quick-ask") && !arguments.contains("--mac-apps")) || arguments.contains("--hand-over") || arguments.contains("--login"),
   let lead = demo.agents.first {
    demo.updateConversation(for: lead.id) {
        $0.loadedTools = ["look_at_app", "click_in_app", "hand_over", "ask_for_login"]
    }
}
let desktopConsentKind = value(after: "--desktop-consent")
if desktopConsentKind != nil, let lead = demo.agents.first {
    demo.computerUse = true
    demo.updateConversation(for: lead.id) { conversation in
        conversation.messages = []
        conversation.loadedTools = ["look_at_app", "capture_window"]
    }
}
if arguments.contains("--quick-ask-text-only"), let deepSeek = demo.providers.first(where: { $0.brand == "deepseek" }) {
    demo.agents[0].providerID = deepSeek.id
    demo.agents[0].model = deepSeek.defaultModel
}
if arguments.contains("--quick-ask-chat-only") {
    demo.agents[0].providerID = LocalBrain.openCode.providerID
}
if arguments.contains("--exchange"), let lead = demo.agents.first, demo.agents.count > 1 {
    let target = demo.agents[1]
    let request = """
    Take over our daily X posts and replies for @studio_notes.

    Research brief:
    - Focus on short, practical insights in plain language.
    - Active accounts to watch: @studio_news, @weekend_notes, @host_diary.
    - Avoid hype or robotic phrasing.

    What to set up now:
    1. Prepare three reply drafts with links to the original posts.
    2. Schedule two weekday routines (daily post at 09:00 and daily replies at 11:00).
    """
    let reply = """
    Takeover complete. I scheduled both weekday routines (daily post at 09:00 and daily replies at 11:00) and left three reply drafts in my chat ready for review.
    """
    let transfer = RoutineHandoff(
        paused: ["Weekly X posts"],
        scheduled: ["Daily X post · Weekdays at 09:00", "Daily X replies · Weekdays at 11:00"],
        problem: nil
    )
    var handoff = Handoff(teammateID: target.id, request: request, reply: reply)
    handoff.outcome = HandoffOutcome(.done)
    handoff.routineHandoff = transfer
    let card = ChatMessage(role: .assistant, content: "", createdAt: now, handoff: handoff)
    demo.updateConversation(for: lead.id) { chat in
        chat.messages.insert(card, at: 0)
    }
}
if arguments.contains("--link-badges"), let lead = demo.agents.first {
    let shipped = ShipPR(
        repo: "fabrica/site", number: 238, title: "Comparison page refresh",
        summary: "Adds structured comparison tables and localized copy.",
        sha: "9f3c1ab", status: .shipped
    )
    let waiting = ShipPR(
        repo: "fabrica/site", number: 247, title: "SEO fixes from site audit",
        summary: "Updates canonical tags, sitemap links and VAT labels.",
        sha: "e41d0e2", status: .pending
    )
    let reply = """
    The content PR is open and passing checks: [PR #248](https://github.com/fabrica/site/pull/248).

    What I checked:
    - Live preview ready on [Vercel deployment](https://fabrica-site.vercel.app/compare) and [Stripe Tax docs](https://docs.stripe.com/tax).
    - Earlier [PR #238](https://github.com/fabrica/site/pull/238) is already merged, and [PR #247](https://github.com/fabrica/site/pull/247) is waiting on your OK.
    - Also verified the [X launch thread](https://x.com/studio_notes/status/12345) and [studio demo](https://studio-notes.example/demo).
    """
    demo.updateConversation(for: lead.id) { chat in
        chat.messages = [
            ChatMessage(role: .user, content: "Where do the PRs and previews stand?", createdAt: now),
            ChatMessage(role: .assistant, content: "", createdAt: now, shipPR: shipped),
            ChatMessage(role: .assistant, content: "", createdAt: now, shipPR: waiting),
            ChatMessage(role: .assistant, content: reply, createdAt: now),
        ]
    }
}
if arguments.contains("--panel-work"), let lead = demo.agents.first {
    let earlier = now.addingTimeInterval(-3 * 86_400)
    demo.updateConversation(for: lead.id) { chat in
        chat.messages.append(contentsOf: [
            ChatMessage(role: .assistant, content: "", createdAt: earlier, activity: Activity(kind: .write, subject: "question-map.md", status: .done)),
            ChatMessage(role: .assistant, content: "", createdAt: earlier, activity: Activity(kind: .write, subject: "2026-12-25-site-audit.md", status: .done)),
            ChatMessage(role: .assistant, content: "", createdAt: earlier, activity: Activity(kind: .write, subject: "ideas-board.md", status: .done)),
            ChatMessage(role: .assistant, content: "", createdAt: now, document: WorkDocument(title: "Q1 launch brief", path: "q1-launch-brief.md", preview: "Summary")),
            ChatMessage(role: .assistant, content: "", createdAt: now, table: DataTable(title: "Weekly channel metrics", columns: ["Channel", "Replies"], rows: [["X", "14"]])),
        ])
    }
}
if arguments.contains("--edit-message"), arguments.contains("--attachments"), let lead = demo.agents.first {
    let source = ChatMessage(role: .assistant, content: "Which report should I use?", createdAt: now)
    var question = ChatMessage(role: .user, content: "Compare April with March.", createdAt: now,
                               replyTo: Quote(messageID: source.id, author: lead.name, text: source.content))
    question.attachments = [.file(agentID: lead.id, path: "Attachments/Quarterly booking report.csv")]
    demo.updateConversation(for: lead.id) { chat in
        chat.messages = [source, question, ChatMessage(role: .assistant, content: "Here are the changes.", createdAt: now)]
    }
}
if arguments.contains("--post-drafts"), let lead = demo.agents.first {
    let drafts = [
        ("studio_news", "What do you wish you had known before opening a second studio?", "I would have tested the handover first. Let somebody else open the studio for a week and write down every question they have."),
        ("weekend_notes", "How do you decide which bookings to take during a busy weekend?", "I start with the calendar, then check whether the team can turn the place around without rushing."),
        ("host_diary", "Which detail do your guests ask about most?", "The entrance. A photo of the right door has saved us a surprising number of late calls.")
    ]
    var pausedActivity = Activity(kind: .schedule, subject: "Weekly X posts", status: .done, output: "Mondays at 09:00")
    pausedActivity.routineChange = .paused
    var scheduledActivity = Activity(kind: .schedule, subject: "Daily X replies", status: .done, output: "Weekdays at 11:00")
    scheduledActivity.routineChange = .scheduled
    var handoffMsg: ChatMessage?
    if demo.agents.count > 1 {
        var handoff = Handoff(teammateID: demo.agents[1].id, request: "Take over X posts and replies.", reply: "Done.")
        handoff.routineHandoff = RoutineHandoff(paused: ["Weekly X posts"], scheduled: ["Daily X replies · Weekdays at 11:00"])
        handoffMsg = ChatMessage(role: .assistant, content: "", createdAt: now, handoff: handoff)
    }
    demo.updateConversation(for: lead.id) { chat in
        chat.messages = [ChatMessage(role: .user, content: "Prepare three replies for review.", createdAt: now)]
        if let handoffMsg { chat.messages.append(handoffMsg) }
        chat.messages.append(ChatMessage(role: .assistant, content: "", createdAt: now, activity: pausedActivity))
        chat.messages.append(ChatMessage(role: .assistant, content: "", createdAt: now, activity: scheduledActivity))
        chat.messages.append(ChatMessage(role: .assistant, content: "Here are three drafts. You can edit each one before copying it.", createdAt: now))
        for (index, item) in drafts.enumerated() {
            var draft = Draft(kind: .message, body: item.2, channel: "X")
            draft.replyToPost = Draft.XPost(url: "https://x.com/\(item.0)/status/\(index + 1)", excerpt: item.1)
            if index < 2 {
                draft.replyToPost?.displayName = index == 0 ? "Studio News" : "Weekend Notes · Design and Architecture"
                draft.replyToPost?.verified = index == 0
                draft.replyToPost?.postedAt = Date.now.addingTimeInterval(-28800)
                let file = index == 0 ? "Parrot" : "Eagle"
                draft.replyToPost?.photo = try? Data(contentsOf: URL(fileURLWithPath: "/Library/User Pictures/Animals/\(file).heic"))
            }
            if arguments.contains("--sent-draft") {
                draft.status = .sent
                draft.sentFrom = "@studio_notes"
                draft.sentPhoto = try? Data(contentsOf: URL(fileURLWithPath: "/Library/User Pictures/Animals/Owl.heic"))
                draft.publishedURL = "https://x.com/studio_notes/status/\(index + 10)"
            }
            chat.messages.append(ChatMessage(role: .assistant, content: "", createdAt: now, draft: draft))
        }
    }
}
try store.save(demo)
defer { try? FileManager.default.removeItem(at: directory) }

/// Streams a long markdown reply word by word, faster than a real model, for --stream-bench.
struct BenchProvider: ChatProvider {
    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            Task {
                let plain = CommandLine.arguments.contains("--bench-plain")
                let count = CommandLine.arguments.firstIndex(of: "--bench-words").flatMap { Int(CommandLine.arguments[$0 + 1]) } ?? 1_200
                let words = (0..<count).map { $0 % 40 == 39 && !plain ? "**done**.\n\n- item \($0)" : "word\($0)" }
                for word in words {
                    continuation.yield(.text(word + " "))
                    try? await Task.sleep(for: .milliseconds(4))
                }
                continuation.finish()
            }
        }
    }
}

/// Never answers, so the snapshot catches a teammate mid-thought.
struct SilentProvider: ChatProvider {
    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { _ in }
    }
}

/// Writes half a reply and stops there, still working: a reply mid-stream, for --streaming.
struct HalfReplyProvider: ChatProvider {
    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.text("Two deposits came in this week: **Villa Olivar**, 500 € on Monday, and the flats, "))
        }
    }
}

/// Looks through its folder four times, then thinks about the next step and stays there: a fold at work,
/// for --commands --working.
final class LookingProvider: ChatProvider, @unchecked Sendable {
    private var step = 0
    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        step += 1
        let first = step == 1
        return AsyncThrowingStream { continuation in
            guard first else {
                continuation.yield(.thinking("Which page to open next"))
                return
            }
            for (index, path) in ["", ".", "", "."].enumerated() {
                continuation.yield(.toolCall(ToolCall(id: "l\(index)", name: "list_files", arguments: #"{"path":"\#(path)"}"#)))
            }
            continuation.finish()
        }
    }
}

/// Starts reasoning and never answers: the "Thinking · N s" line under a working teammate, for
/// --thinking.
struct ThinkingProvider: ChatProvider {
    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in continuation.yield(.thinking("Looking at the deposits")) }
    }
}

/// Asks to run a command, so the snapshot shows a live approval.
struct AskingProvider: ChatProvider {
    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.text("I'll ask a public routing service."))
            continuation.yield(.toolCall(ToolCall(
                id: "call_1", name: "run_command",
                arguments: #"{"command":"curl -s 'https://router.project-osrm.org/route/v1/driving/-4.499,36.675;-4.531,36.663' | jq '.routes[0].duration / 60 | round'","reason":"Driving time from Málaga airport to the villa, from OpenStreetMap routing."}"#
            )))
            continuation.finish()
        }
    }
}

/// Asks before making a picture: --studio with --approval.
struct PicturingProvider: ChatProvider {
    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.text("One frame first, so you can say yes to the look before I cut anything."))
            continuation.yield(.toolCall(ToolCall(
                id: "call_1", name: "make_image",
                arguments: #"{"prompt":"The same villa at night, the pool lit from below, the olive tree kept on the left. Text: “Summer opens Friday”.","name":"night","aspect_ratio":"9:16"}"#
            )))
            continuation.finish()
        }
    }
}

/// Asks to commit its change once the tests pass: a code approval for --commit.
struct CommittingProvider: ChatProvider {
    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.text("Committing just Retry.swift; the rest of the tree stays as it is."))
            continuation.yield(.toolCall(ToolCall(
                id: "call_1", name: "run_command",
                arguments: #"{"command":"git add Sources/Billing/Retry.swift && git commit -m 'Retry a failed charge three times, two seconds apart'","reason":"Commits the retry change on its own."}"#
            )))
            continuation.finish()
        }
    }
}

/// Starts the project's dev server in the background, then says so: a live job for --jobs.
struct ServingProvider: ChatProvider {
    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            if turns.last?.role == .tool {
                continuation.yield(.text("The dev server is up; I'll keep it running while I work on the form."))
            } else {
                continuation.yield(.toolCall(ToolCall(
                    id: "call_1", name: "run_command",
                    arguments: #"{"command":"make dev","reason":"To try the booking form while I change it.","background":true}"#
                )))
            }
            continuation.finish()
        }
    }
}

/// Writes a file and edits another, then says so: write and edit cards with Restore, for --restore.
final class EditingProvider: ChatProvider, @unchecked Sendable {
    private var step = 0
    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        step += 1
        let step = step
        return AsyncThrowingStream { continuation in
            switch step {
            case 1:
                continuation.yield(.toolCall(ToolCall(id: "w", name: "write_file", arguments: #"{"path":"villas.md","content":"| Villa | Night |\n| Olivar | 2,900 |\n"}"#)))
            case 2:
                continuation.yield(.toolCall(ToolCall(id: "e", name: "edit_file", arguments: #"{"path":"offsite/plan.md","old_text":"Budget: 2,600","new_text":"Budget: 2,900"}"#)))
            default:
                continuation.yield(.text("The plan now carries Villa Olivar at 2,900 a night, and the comparison is in villas.md."))
            }
            continuation.finish()
        }
    }
}

/// Lead lists its files and asks Fleet, Fleet answers, Lead concludes, each call taking its time
/// before and after its first word: for --timeline.
final class TimedProvider: ChatProvider, @unchecked Sendable {
    private var step = 0
    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        step += 1
        let step = step
        return AsyncThrowingStream { continuation in
            Task {
                func wait(_ seconds: Double) async { try? await Task.sleep(for: .milliseconds(Int(seconds * 1000))) }
                switch step {
                case 1:
                    await wait(0.7)
                    continuation.yield(.text("Checking the numbers with Fleet. "))
                    continuation.yield(.toolCall(ToolCall(id: "l", name: "list_files", arguments: "{}")))
                    continuation.yield(.toolCall(ToolCall(id: "a", name: "ask_teammate", arguments: #"{"teammate":"Fleet","message":"How many invoices are still bouncing?"}"#)))
                    await wait(0.3)
                    continuation.yield(.usage(TokenUsage(input: 8_420, output: 96, cached: 7_900)))
                case 2:
                    await wait(1.1)
                    continuation.yield(.text("2 invoices, drafts ready."))
                    await wait(1.4)
                    continuation.yield(.usage(TokenUsage(input: 5_110, output: 212, reasoning: 140)))
                default:
                    await wait(0.4)
                    continuation.yield(.text("Fleet says 2 are still bouncing; the drafts are ready."))
                    await wait(0.5)
                    continuation.yield(.usage(TokenUsage(input: 8_730, output: 41, cached: 8_400)))
                }
                continuation.finish()
            }
        }
    }
}

/// Answers once and reports its plan's windows, as Claude Code does: for --usage.
struct PlanReportingProvider: ChatProvider {
    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.planUsage(
                used: 0.66, resetsAt: Date().addingTimeInterval(2 * 3_600 + 39 * 60),
                weekly: 0.79, weeklyResetsAt: Date().addingTimeInterval(3 * 86_400 + 23 * 3_600)
            ))
            continuation.yield(.text("Done."))
            continuation.finish()
        }
    }
}

/// Hears someone talking and never finishes the turn: a call caught mid-sentence, for --call.
final class TalkingListener: CallListening, @unchecked Sendable {
    private var stopped = false
    func listen(level: @escaping @Sendable (Double) -> Void) async throws -> String? {
        while !stopped {
            level(0.75)
            try? await Task.sleep(for: .milliseconds(80))
        }
        return nil
    }
    func stop() { stopped = true }
}

/// Calendar already allowed, with one event, so the snapshot can show a read and an add.
struct SnapshotMacApps: MacAppsBridge {
    func access(_ app: MacApp) -> MacAppAccess { app == .calendar ? .allowed : .notAsked }
    func requestAccess(_ app: MacApp) async -> Bool { false }
    func events(from start: Date, to end: Date) async throws -> [CalendarEvent] {
        guard let at = MacAppDates.parse("2026-11-05T11:00") else { return [] }
        return [CalendarEvent(title: "Cleaner, both flats", start: at, end: at.addingTimeInterval(3600), location: "Málaga", calendar: "Home")]
    }
    func addEvent(_ event: CalendarEvent, notes: String?) async throws {}
    func reminders(includeDone: Bool) async throws -> [ReminderItem] { [] }
    func addReminder(_ reminder: ReminderItem) async throws {}
    func contacts(matching query: String) async throws -> [ContactCard] { [] }
}

/// Looks up Thursday, then asks to add lunch, and stops on the approval card.
final class MacCardProvider: ChatProvider, @unchecked Sendable {
    private var calls = 0

    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        let call = calls
        calls += 1
        return AsyncThrowingStream { continuation in
            if call == 0 {
                continuation.yield(.toolCall(ToolCall(
                    id: "call_1", name: "calendar_events", arguments: #"{"from":"2026-11-05","to":"2026-11-05"}"#
                )))
            } else {
                continuation.yield(.text("Thursday is the cleaner at 11, then I can add lunch."))
                continuation.yield(.toolCall(ToolCall(
                    id: "call_2", name: "add_calendar_event",
                    arguments: #"{"title":"Lunch with Lucía","start":"2026-11-05T13:00","location":"Málaga"}"#
                )))
            }
            continuation.finish()
        }
    }
}

/// Looks at Safari, then asks to click its Reload button, and stops on that card.
final class ComputerProvider: ChatProvider, @unchecked Sendable {
    private var calls = 0

    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        let call = calls
        calls += 1
        return AsyncThrowingStream { continuation in
            if call == 0, arguments.contains("--login") {
                continuation.yield(.text("I'll need your login for the booking site."))
                continuation.yield(.toolCall(ToolCall(
                    id: "call_1", name: "ask_for_login", arguments: #"{"site":"villaolivar.es","reason":"to check the booking"}"#
                )))
            } else if call == 0 {
                continuation.yield(.toolCall(ToolCall(
                    id: "call_1", name: "look_at_app", arguments: #"{"app":"Safari","reason":"to see the booking page"}"#
                )))
            } else if arguments.contains("--hand-over") {
                continuation.yield(.text("The booking page wants you signed in first."))
                continuation.yield(.toolCall(ToolCall(
                    id: "call_2", name: "hand_over", arguments: #"{"app":"Safari","task":"Sign in to the booking site with your account."}"#
                )))
            } else {
                continuation.yield(.text("The booking page is stuck on an old price. I'll reload it."))
                continuation.yield(.toolCall(ToolCall(
                    id: "call_2", name: "click_in_app", arguments: #"{"app":"Safari","ref":"e2","reason":"reload the booking page"}"#
                )))
            }
            continuation.finish()
        }
    }
}

/// Safari with a few controls, so the computer cards have something to read.
struct SnapshotDesktop: DesktopReader {
    func toolURL() -> URL? { URL(fileURLWithPath: "/opt/homebrew/bin/agent-desktop") }
    func isTrusted() -> Bool { true }
    func openApps() async throws -> [String] { ["Finder", "Safari"] }
    func look(at app: String) async throws -> DesktopWindow {
        DesktopWindow(
            app: app, snapshotID: "s1",
            outline: "window “Villa Olivar · Booking”\n  button “Reload” [e2]\n  textfield “Address” = villaolivar.es/book [e3]\n  text “3 nights · 2,600 €”",
            controls: ["e2": "button “Reload”", "e3": "textfield “Address”"]
        )
    }
    func act(_ action: DesktopAction) async throws -> String { "Done." }
}

/// Lead asks Rentals and Fleet at once; each answers in a line.
final class HoldProvider: ChatProvider, @unchecked Sendable {
    private var calls = 0

    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        let call = calls
        calls += 1
        let isLead = tools.contains { $0.name == "ask_teammate" } && model == "claude-opus-5-5"
        return AsyncThrowingStream { continuation in
            if isLead, call == 0 {
                continuation.yield(.toolCall(ToolCall(
                    id: "call_1", name: "ask_teammate", arguments: #"{"teammate":"Rentals","message":"Can Villa Olivar take 12 on the 10th?"}"#
                )))
                continuation.yield(.toolCall(ToolCall(
                    id: "call_2", name: "ask_teammate", arguments: #"{"teammate":"Fleet","message":"Quote the minibus from the airport, both ways."}"#
                )))
            } else if model == "gpt-5" {
                continuation.yield(.text("Transportes Ruiz: 16 seats, 180 € each way, 360 € in all. I can book it today."))
            } else {
                continuation.yield(.text("Yes, the 10th to the 13th is free. 2,600 € for 3 nights."))
            }
            continuation.finish()
        }
    }
}

let hold = HoldProvider()
// --tall: a settings page laid out in the main window and tall enough to show all of it; the
// Settings window itself is a fixed 780 by 600.
let tallSettings = arguments.contains("--tall")
let settingsSize = tallSettings ? NSSize(width: 1100, height: 1400) : NSSize(width: 780, height: 600)
let timed = TimedProvider()
let looking = LookingProvider()
/// Safe benign Notes window observer + capturer for live consent-card snapshots.
struct SnapshotConsentBackend: DesktopObserver, DesktopCapturer {
    let target = DesktopTarget(
        app: DesktopAppInstance(appName: "Notes", bundleID: "com.apple.Notes", processID: 4100),
        window: DesktopWindowID(windowID: "win-budget", title: "Budget", documentIdentity: "doc-budget")
    )
    var backendKind: DesktopBackendKind { .nativeAX }
    var capabilities: DesktopCapabilities { [.listApps, .observeAX, .captureWindow] }
    var supportsCapture: Bool { true }
    func availability() -> DesktopAvailability { .ready(backend: .nativeAX, capabilities: capabilities) }
    func openApps() async throws -> [DesktopAppInstance] { [target.app] }
    func resolveTarget(app: String, preferredTarget: DesktopTarget?) async throws -> DesktopTarget? { target }
    func observe(app: String, preferredTarget: DesktopTarget?) async throws -> DesktopObservation {
        let gen = DesktopSnapshotGeneration(backend: .nativeAX, snapshotID: "s1", sequence: 1, capturedAt: .now)
        let heading = DesktopControl(
            ref: "e1", backendRef: "nativeax:e1", role: "textfield", label: "Heading", value: "Q4 Plan",
            bounds: DesktopRect(x: 40, y: 40, width: 220, height: 32), supportedOperations: [.focus, .setValue]
        )
        return DesktopObservation(
            target: target,
            targetIdentityVerified: true,
            generation: gen,
            outline: "window “Budget”\n  textfield “Heading” = Q4 Plan [e1]",
            controls: ["e1": heading],
            windowBounds: DesktopRect(x: 0, y: 0, width: 800, height: 600)
        )
    }
    func capture(_ request: DesktopCaptureRequest) async throws -> DesktopCaptureResult {
        DesktopCaptureResult(
            target: target, mediaType: "image/png", bytes: Data([0x89, 0x50, 0x4E, 0x47]),
            width: 220, height: 120, capturedAt: .now, frameHash: "snap"
        )
    }
}

final class SnapshotConsentProvider: ChatProvider, @unchecked Sendable {
    let kind: String
    private var step = 0
    init(kind: String) { self.kind = kind }
    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        let current = step
        step += 1
        return AsyncThrowingStream { continuation in
            if current == 0 {
                continuation.yield(.toolCall(ToolCall(
                    id: "c1", name: "look_at_app", arguments: #"{"app":"Notes","reason":"Check the Budget table"}"#
                )))
            } else if current == 1, kind == "crop" || kind == "upload" {
                continuation.yield(.toolCall(ToolCall(
                    id: "c2", name: "capture_window",
                    arguments: #"{"app":"Notes","reason":"Inspect the chart region","x":40,"y":40,"width":220,"height":120}"#
                )))
            } else if current == 1, kind == "full" {
                continuation.yield(.toolCall(ToolCall(
                    id: "c2", name: "capture_window",
                    arguments: #"{"app":"Notes","reason":"Inspect full Budget layout"}"#
                )))
            } else {
                continuation.yield(.text("Understood, I won't look at Notes."))
            }
            continuation.finish()
        }
    }
}

final class SnapshotSlowLiveProvider: ChatProvider, @unchecked Sendable {
    func stream(model: String, turns: [ChatTurn], tools: [ToolSpec]) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.text("Checking hotels in Madrid…"))
            let task = Task {
                try? await Task.sleep(for: .seconds(10))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

let liveStateArg = value(after: "--live")
let showsComputer = (arguments.contains("--computer") && !arguments.contains("--island") && !arguments.contains("--quick-ask") && !arguments.contains("--mac-apps")) || arguments.contains("--hand-over") || arguments.contains("--login")
let computer = ComputerProvider()
let consentProvider = desktopConsentKind.map(SnapshotConsentProvider.init) ?? (liveStateArg == "approval" ? SnapshotConsentProvider(kind: "read") : nil)
let slowLiveProvider: SnapshotSlowLiveProvider? = (liveStateArg == "working" || liveStateArg == "queued") ? SnapshotSlowLiveProvider() : nil
let consentBackend = SnapshotConsentBackend()
let macCard = MacCardProvider()
let model = AppModel(
    store: store, secrets: NoSecrets(),
    makeProvider: { _, _ in
        if let consentProvider { return consentProvider as any ChatProvider }
        if let slowLiveProvider { return slowLiveProvider as any ChatProvider }
        if showsMacCard { return macCard as any ChatProvider }
        if showsComputer { return computer as any ChatProvider }
        if arguments.contains("--hold") { return hold as any ChatProvider }
        if arguments.contains("--stream-bench") { return BenchProvider() as any ChatProvider }
        if showsJobs { return ServingProvider() as any ChatProvider }
        if showsRestore { return editing as any ChatProvider }
        if showsTimeline { return timed as any ChatProvider }
        if arguments.contains("--usage") { return PlanReportingProvider() as any ChatProvider }
        if arguments.contains("--commands"), arguments.contains("--working") { return looking as any ChatProvider }
        if arguments.contains("--thinking") { return ThinkingProvider() as any ChatProvider }
        if arguments.contains("--streaming") { return HalfReplyProvider() as any ChatProvider }
        if arguments.contains("--commit") { return CommittingProvider() as any ChatProvider }
        if studio != nil, arguments.contains("--approval") { return PicturingProvider() as any ChatProvider }
        return arguments.contains("--approval") ? AskingProvider() : SilentProvider()
    },
    // Balances from a made-up answer: a snapshot never calls a provider.
    oauthFetch: { request in
        let body = switch request.url?.host() {
        case "api.deepseek.com": #"{"balance_infos":[{"currency":"USD","total_balance":"18.40"}]}"#
        case "openrouter.ai": #"{"data":{"usage":4.2,"limit":20}}"#
        default: "{}"
        }
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    },
    macApps: showsMacCard ? SnapshotMacApps() : SystemMacApps(),
    telegramFetch: { request in
        // A bot that exists, for the Chat apps tab; nothing is sent anywhere.
        let result: Any = request.url?.lastPathComponent == "getMe" ? ["username": "marta_crew_bot"] : []
        return try JSONSerialization.data(withJSONObject: ["ok": true, "result": result])
    },
    slackFetch: { request in
        let reply: [String: Any] = request.url?.lastPathComponent == "auth.test"
            ? ["ok": true, "team": "Villa Olivar"] : ["ok": true, "url": "wss://example.invalid"]
        return try JSONSerialization.data(withJSONObject: reply)
    },
    imageFetch: { _ in throw URLError(.notConnectedToInternet) },
    desktop: showsComputer ? SnapshotDesktop() as any DesktopReader : AgentDesktop(),
    nativeDesktopObserver: (desktopConsentKind != nil || liveStateArg == "approval") ? (consentBackend as any DesktopObserver) : UnavailableDesktopObserver(),
    desktopCapturer: (desktopConsentKind != nil || liveStateArg == "approval") ? (consentBackend as any DesktopCapturer) : UnavailableDesktopCapturer(),
    fetchGitHubPRStatus: { _ in .open }
)
if let studio, let lead = model.agents.first {
    let folder = model.localWorkspace(for: lead.id)!.root.appendingPathComponent("media")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for name in studioFiles { try FileManager.default.copyItem(at: studio.appendingPathComponent(name), to: folder.appendingPathComponent(name)) }
}
// Two skills, so the library and the editors have something to show.
let extraSkills = arguments.contains("--many-skills")
    ? ["Briefs", "Calendar", "Editing", "Invoices", "Meeting notes", "Research", "Translation"].map { ($0, "Demo skill") }
    : []
for (name, summary) in extraSkills + [
    ("Invoice Chaser", "Writes polite reminders for unpaid invoices, firmer after 30 days."),
    ("Brand Voice", "Rewrites drafts in the house tone: short, warm, no exclamation marks."),
] {
    let folder = directory.appendingPathComponent("skill-sources").appendingPathComponent(name)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try "---\nname: \(name)\ndescription: \(summary)\n---\n# \(name)\n".write(
        to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8
    )
    let skill = try model.installSkill(from: folder)
    model.setTeammates(Set(model.agents.prefix(name == "Invoice Chaser" ? 1 : 3).map(\.id)), usingSkill: skill.id)
}
if let photo = value(after: "--photo") { try model.setUserPhoto(from: URL(fileURLWithPath: photo)) }
// The teammate panel is a remembered preference; snapshots set it every run.
UserDefaults.standard.set(arguments.contains("--panel"), forKey: "showsTeammatePanel")
UserDefaults.standard.set(
    arguments.contains("--panel-settings") ? "settings"
        : arguments.contains("--panel-computer") ? "computer"
        : arguments.contains("--panel-work") ? "work" : "overview",
    forKey: "teammatePanelTab"
)
if arguments.contains("--panel-settings") || arguments.contains("--panel-computer") || arguments.contains("--panel-work") {
    UserDefaults.standard.set(true, forKey: "showsTeammatePanel")
}
let selected = demo.agents[min(agentIndex, demo.agents.count - 1)].id
model.selectedAgentID = selected
if let project = value(after: "--project") { model.setProject(URL(fileURLWithPath: project), for: selected) }
if arguments.contains("--fresh") { model.clearConversation(selected) }
if arguments.contains("--room"), let room = model.rooms.first {
    model.selectedRoomID = room.id
    if arguments.contains("--reply") {
        model[composer: .room(room.id)].replyID = room.messages.last { !$0.content.isEmpty }?.id
    }
    if arguments.contains("--fresh") { model.clearRoom(room.id) }
    if arguments.contains("--working") { model.post("and the Friday dinner?", to: room.id) }
}
if arguments.contains("--routine-run"), let routine = model.routines(of: selected).first {
    model.clearConversation(selected)
    model.runRoutineNow(routine.id)
}
// --remote <scene>: the selected teammate works in a remote workspace.
if let scene = value(after: "--remote").flatMap(RemoteDemo.init) { model.showRemoteDemo(scene, on: selected, now: now) }
if arguments.contains("--approval") {
    model.send(studio == nil ? "how long is the drive from the airport?" : "now one at night, for stories", to: selected)
}
if arguments.contains("--attention"), let rentals = demo.agents.first(where: { $0.name == "Rentals" }) {
    model.send("push the release branch", to: rentals.id)
}
// --commit: a teammate in a code project asks before committing its change.
if arguments.contains("--commit") {
    model.send("billing tests pass, commit it", to: selected)
}
if arguments.contains("--island") {
    if arguments.contains("--computer") {
        model.setComputerUse(true)
        model.submitDesktopRequest("Check the booking page in Safari", to: demo.agents[2].id, intendedApp: DesktopAppInstance(appName: "Safari", bundleID: "com.apple.Safari", processID: 4242), mode: .guide)
    } else {
        model.send("sort the airport run for Friday", to: demo.agents[2].id)
    }
}
// --file: a brief the Lead wrote, as a card with Save, Show and Open.
if arguments.contains("--file") {
    let space = model.localWorkspace(for: selected)!
    try? space.prepare()
    let file = space.root.appendingPathComponent("competitor-brief.md")
    try? String(repeating: "| Product | Price |\n", count: 120).write(to: file, atomically: true, encoding: .utf8)
}
if arguments.contains("--attachments") {
    let destination: ComposerPlace = model.selectedRoomID.map(ComposerPlace.room) ?? .chat(selected)
    let report = directory.appendingPathComponent("Quarterly booking report.csv")
    try "month,bookings\nApril,16".write(to: report, atomically: true, encoding: .utf8)
    var files = [report]
    if arguments.contains("--missing-file") { files.append(directory.appendingPathComponent("Missing.pdf")) }
    if let image = value(after: "--attach-image") { files.insert(URL(fileURLWithPath: image), at: 0) }
    model.attachFiles(files, in: destination)
    if let skill = model.skills.first {
        model[composer: destination].chips.append(Suggestion(reference: .skill(skill.id), title: skill.name, detail: "", insert: ""))
    }
}
// --picture path: a picture sent with a line, as if pasted; the teammate is still thinking.
if let picture = value(after: "--picture"), let data = FileManager.default.contents(atPath: picture),
   let reference = try? model.importPastedImage(data, for: selected) {
    model.send("this is the villa's new sign, does it read well?", to: selected, references: [reference])
}
if showsMacCard {
    model.send("what's on Thursday, and put lunch with Lucía at 13:00", to: selected)
}
if arguments.contains("--hold") {
    model.send("plan the offsite transport and the villa", to: selected)
}
if let consentKind = desktopConsentKind {
    model.setComputerUse(true)
    model.submitDesktopRequest(
        "Check the Budget table in Notes.",
        to: selected,
        intendedApp: consentBackend.target.app,
        mode: .guide
    )
    Task { @MainActor in
        @MainActor func waitNextCard(after previousID: UUID?) async -> UUID? {
            let limit = Date().addingTimeInterval(2.0)
            while Date() < limit {
                if let card = model.pendingApproval(of: selected), card.id != previousID {
                    return card.id
                }
                try? await Task.sleep(for: .milliseconds(15))
            }
            return nil
        }
        if let readID = await waitNextCard(after: nil) {
            if consentKind == "denied" {
                model.resolveApproval(readID, approve: false)
            } else if consentKind == "crop" || consentKind == "full" || consentKind == "upload" {
                model.resolveApproval(readID, approve: true)
                if let captureID = await waitNextCard(after: readID), consentKind == "upload" {
                    model.resolveApproval(captureID, approve: true)
                    _ = await waitNextCard(after: captureID)
                }
            }
        }
    }
}
if showsComputer {
    model.setComputerUse(true)
    model.send("the villa's booking page looks wrong, can you check it in Safari?", to: selected)
    // Allow the look, so the snapshot stops on the click.
    if !arguments.contains("--login") { Task { @MainActor in
        while !model.isWaitingForApproval(selected) { try? await Task.sleep(for: .milliseconds(20)) }
        if let look = model.messages(for: selected).last(where: { $0.activity?.kind == .lookAt }) {
            model.resolveApproval(look.id, approve: true)
        }
    } }
}
if showsJobs {
    // A small project whose commands really run: the jobs behind the cards and the panel.
    let space = model.localWorkspace(for: selected)!
    try space.prepare()
    try """
    dev:
    \t@echo "Serving on localhost:5173"; sleep 8
    test:
    \t@echo "PASS booking"; echo "PASS pricing"; echo "Tests: 48 passed, 48 total"
    watch:
    \t@echo "watching src/ for changes…"; sleep 8

    """.write(to: space.root.appendingPathComponent("Makefile"), atomically: true, encoding: .utf8)
    _ = try? model.jobs.start("make test", in: space.root, agentID: selected, fenced: false, id: "j-81c0")
    if (try? model.jobs.start("make watch", in: space.root, agentID: selected, fenced: false, id: "j-c7d1")) != nil {
        model.stopJob("j-c7d1")
    }
    // The dev server goes through the real tool call and its approval card.
    model.send("Start the dev server too.", to: selected)
    Task { @MainActor in
        while !model.isWaitingForApproval(selected) { try? await Task.sleep(for: .milliseconds(20)) }
        if let card = model.messages(for: selected).last(where: { $0.activity?.status == .waiting }) {
            model.resolveApproval(card.id, approve: true)
        }
    }
}
if showsRestore {
    let space = model.localWorkspace(for: selected)!
    try space.prepare()
    try space.write("offsite/plan.md", "Villa Olivar, 3 nights\nBudget: 2,600 a night\n")
    model.clearConversation(selected)
    model.send("Use the new price for Olivar and keep a comparison.", to: selected)
    // The person then takes the comparison back.
    Task { @MainActor in
        while model.isStreaming(selected) || model.messages(for: selected).count < 4 { try? await Task.sleep(for: .milliseconds(20)) }
        if let written = model.messages(for: selected).first(where: { $0.activity?.kind == .write }) {
            model.restore(written.id, of: selected)
        }
    }
}
if arguments.contains("--call") {
    model.makeListener = { TalkingListener() }
    model.startCall(with: selected)
}
if arguments.contains("--usage") {
    model.send("how much plan is left?", to: selected)
}
if showsContext {
    // A window the demo conversation fills to about four fifths: measured, then set.
    let window = Int(value(after: "--window") ?? "") ?? 6_700
    model.contextWindow = { _ in window }
    model.send("Which one has parking?", to: selected)
}
if arguments.contains("--working") || arguments.contains("--thinking") || arguments.contains("--streaming"), !arguments.contains("--room") {
    model.send("can you check the deposits for this week?", to: selected)
}

if arguments.contains("--mail") || arguments.contains("--mail-settings") {
    _ = try? model.saveMailAccount(
        MailAccount(address: "contacto@villaolivar.es", name: "Villa Olivar", host: "smtp.ionos.es", port: 465, security: .ssl),
        password: "demo"
    )
}
if arguments.contains("--x-settings") || arguments.contains("--post-drafts") {
    _ = try? model.saveXCredentials(
        apiKey: "demo-key", apiSecret: "demo-secret",
        accessToken: "demo-token", accessSecret: "demo-token-secret",
        handle: "studio_notes"
    )
    let profile = try? Data(contentsOf: URL(fileURLWithPath: "/Library/User Pictures/Animals/Owl.heic"))
    model.seedDemoVerifiedXAccount(handle: "studio_notes", displayName: "Studio Notes", photo: profile)
}
let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: size[0], height: size[1]),
    styleMask: [.titled, .closable, .miniaturizable, .resizable],
    backing: .buffered,
    defer: false
)
WindowChrome.configure(window)
window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
if arguments.contains("--icon") || arguments.contains("--gallery") {
    // Static art: render straight from SwiftUI at 1x points = pixels for the icon.
    let view = arguments.contains("--icon")
        ? AnyView(AppIconView(dark: dark))
        : AnyView(CharacterGallery().environment(\.colorScheme, dark ? .dark : .light))
    let renderer = ImageRenderer(content: view)
    renderer.scale = arguments.contains("--icon") ? 1 : 2
    guard let image = renderer.nsImage,
          let tiff = image.tiffRepresentation,
          let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    else { exit(1) }
    try png.write(to: output)
    print("wrote \(output.path)")
    exit(0)
}
if arguments.contains("--exchange"), let card = model.messages(for: selected).first(where: { $0.handoff != nil }),
   let target = card.handoff?.teammateID {
    let host = NSHostingView(rootView: HandoffExchange(cardID: card.id, senderID: selected, recipientID: target).environment(model))
    host.safeAreaRegions = []
    window.setContentSize(host.fittingSize)
    window.contentView = host
} else if arguments.contains("--onboarding") {
    let stepIndex = value(after: "--onboarding").flatMap(Int.init) ?? 0
    let step = OnboardingView.Step(rawValue: stepIndex) ?? .teammate
    window.contentView = NSHostingView(rootView: OnboardingView(initialStep: step).environment(model))
} else if arguments.contains("--editor"), let agent = model.agent(selected) {
    window.setContentSize(NSSize(width: 1080, height: 760))
    // A sheet has no title bar, so neither does its picture.
    let editor = NSHostingView(rootView: AgentEditor(agent: agent).environment(model))
    editor.safeAreaRegions = []
    window.contentView = editor
} else if arguments.contains("--room-editor"), let room = model.rooms.first {
    window.setContentSize(NSSize(width: 480, height: 560))
    window.contentView = NSHostingView(rootView: RoomEditor(room: room).environment(model))
} else if arguments.contains("--memory"), let agent = model.agent(selected) {
    window.setContentSize(NSSize(width: 520, height: 520))
    window.contentView = NSHostingView(rootView: MemorySheet(agent: agent).environment(model))
} else if arguments.contains("--routine-editor"), let routine = model.routines(of: selected).first {
    if arguments.contains("--webhook") {
        let semaphore = DispatchSemaphore(value: 0)
        Task { @MainActor in
            await model.setRoutineWebhook(true, for: routine.id)
            semaphore.signal()
        }
        while semaphore.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }
    window.setContentSize(NSSize(width: 460, height: 560))
    window.contentView = NSHostingView(rootView: RoutineEditor(routine: model.routine(routine.id) ?? routine).environment(model))
} else if arguments.contains("--routines"), let agent = model.agent(selected) {
    if arguments.contains("--calendar") {
        // The feed on, so the footer shows its menu.
        let semaphore = DispatchSemaphore(value: 0)
        Task { @MainActor in
            await model.setCalendarFeed(true)
            semaphore.signal()
        }
        while semaphore.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }
    window.setContentSize(NSSize(width: 520, height: 500))
    window.contentView = NSHostingView(rootView: RoutinesSheet(agent: agent, now: now).environment(model))
} else if arguments.contains("--connectors") {
    window.setContentSize(NSSize(width: 780, height: 600))
    window.contentView = NSHostingView(rootView: SettingsView(startOn: .connectors).environment(model))
} else if arguments.contains("--connector-editor"),
          let connector = model.connectors.dropFirst(value(after: "--connector").flatMap(Int.init) ?? 0).first {
    window.setContentSize(NSSize(width: 560, height: 660))
    window.contentView = NSHostingView(rootView: ConnectorEditor(connector: connector).environment(model))
} else if let section = value(after: "--library").flatMap(LibraryView.Section.init(rawValue:)) {
    window.setContentSize(NSSize(width: 1040, height: 700))
    window.contentView = NSHostingView(rootView: LibraryView(section: section, template: value(after: "--template")).environment(model))
} else if arguments.contains("--edit-message"),
          let prompt = model.messages(for: selected).last(where: { $0.role == .user && $0.author == nil && $0.routineID == nil }),
          let edit = model.prepareEdit(prompt.id, in: selected) {
    window.setContentSize(NSSize(width: 480, height: 300))
    window.contentView = NSHostingView(rootView: PromptEditor(edit: edit).environment(model))
} else if arguments.contains("--plus-menu") {
    let section = value(after: "--plus-section").flatMap(ComposerSection.init(rawValue:))
    let place: ComposerPlace = model.selectedRoomID.map(ComposerPlace.room) ?? .chat(selected)
    if let skill = model.skills.first {
        model[composer: place].chips.append(Suggestion(reference: .skill(skill.id), title: skill.name, detail: skill.summary, insert: ""))
    }
    let menu = NSHostingView(rootView: PlusMenu(place: place, section: section).environment(model).ignoresSafeArea())
    window.contentView = menu
    window.setContentSize(menu.fittingSize)
} else if arguments.contains("--settings") {
    window.setContentSize(NSSize(width: 780, height: 600))
    let tab: SettingsView.Tab = showsVoice ? .general : .brains
    window.contentView = NSHostingView(rootView: SettingsView(startOn: tab).environment(model))
} else if showsTimeline, let lead = demo.agents.first(where: { $0.name == "Lead" }) {
    model.send("what's up with invoices?", to: lead.id)
    while model.isStreaming(lead.id) { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    window.setContentSize(NSSize(width: 680, height: 540))
    if let timeline = model.timelines.timelines.last {
        window.contentView = NSHostingView(rootView: AnswerTimelineSheet(id: timeline.id).environment(model))
    }
} else if arguments.contains("--crew-import") {
    // A project's agents, one of them named like a teammate already here.
    let agents = directory.appendingPathComponent("site/.claude/agents")
    try? FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
    let files = [
        ("reviewer.md", "---\nname: code-reviewer\ndescription: Reviews every change for bugs and unclear names. Use after edits.\n---\nReview the diff."),
        ("fleet.md", "---\nname: Fleet\ndescription: Keeps the trucking app's invoices straight.\n---\nInvoices."),
        ("writer.md", "---\nname: release-notes\ndescription: Writes the release notes from the merged work.\n---\nWrite them."),
    ]
    for (name, text) in files { try? text.write(to: agents.appendingPathComponent(name), atomically: true, encoding: .utf8) }
    window.setContentSize(NSSize(width: 560, height: 600))
    // --formats: the first step, before a file is chosen.
    let preview = arguments.contains("--formats") ? nil : try? model.previewCrew(at: directory.appendingPathComponent("site"))
    window.contentView = NSHostingView(rootView: CrewImportSheet(preview: preview).environment(model))
} else if arguments.contains("--storage") {
    // A folder with something in each part, and a teammate who is gone.
    let folder = store.fileURL.deletingLastPathComponent()
    let files: [(String, Int)] = [
        ("Workspaces/\(demo.agents[0].id)/Attachments/plan.pdf", 2_400_000),
        ("Workspaces/\(demo.agents[1].id)/villas.md", 380_000),
        ("Spill/\(demo.agents[2].id)/run_command-1.txt", 640_000),
        ("Checkpoints/\(demo.agents[0].id)/a", 900_000),
        ("Checkpoints/\(demo.agents[1].id)/b", 300_000),
        ("Backups/state-2026-11-05.json", 610_000),
        ("Backups/state-2026-11-06.json", 640_000),
        ("Skills/brand-voice/SKILL.md", 40_000),
        ("Workspaces/\(UUID())/notes.md", 120_000),
    ]
    for (path, bytes) in files {
        let url = folder.appendingPathComponent(path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(repeating: 65, count: bytes).write(to: url)
    }
    window.setContentSize(NSSize(width: 1100, height: 1300))
    window.contentView = NSHostingView(rootView: SettingsView(startOn: .storage, embedded: true).environment(model))
} else if arguments.contains("--usage") {
    window.setContentSize(NSSize(width: 860, height: 760))
    window.contentView = NSHostingView(rootView: SettingsView(startOn: .usage, now: now).environment(model))
} else if arguments.contains("--mail-settings") {
    window.setContentSize(NSSize(width: 780, height: 600))
    window.contentView = NSHostingView(rootView: SettingsView(startOn: .mail).environment(model))
} else if arguments.contains("--x-settings") {
    window.setContentSize(NSSize(width: 780, height: 640))
    window.contentView = NSHostingView(rootView: SettingsView(startOn: .x).environment(model))
} else if arguments.contains("--daytona-settings") {
    window.setContentSize(settingsSize)
    window.contentView = NSHostingView(rootView: SettingsView(startOn: .daytona, embedded: tallSettings).environment(model))
} else if arguments.contains("--remote-settings") {
    window.setContentSize(settingsSize)
    window.contentView = NSHostingView(rootView: SettingsView(startOn: .remote, embedded: tallSettings).environment(model))
} else if arguments.contains("--mac-apps") {
    if arguments.contains("--computer") { model.setComputerUse(true) }
    window.setContentSize(settingsSize)
    window.contentView = NSHostingView(rootView: SettingsView(startOn: .macApps, embedded: tallSettings).environment(model))
} else if arguments.contains("--chat-apps") {
    let semaphore = DispatchSemaphore(value: 0)
    Task { @MainActor in
        try? await model.connectTelegram(token: "123456789:test-not-a-real-telegram-token", agentID: selected, listen: false)
        try? await model.connectSlack(appToken: "xapp-test-not-a-real-token", botToken: "xoxb-test-not-a-real-token", agentID: selected, listen: false)
        semaphore.signal()
    }
    while semaphore.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    window.contentView = NSHostingView(rootView: SettingsView(startOn: .chatApps).environment(model))
} else if arguments.contains("--vault") {
    for (site, user) in [("bank.example.com", "marta@ruiz.es"), ("villaolivar.es", "reservas@villaolivar.es")] {
        _ = try? model.saveLogin(site: site, username: user, password: "demo")
    }
    _ = try? model.saveCard(name: "Work Visa", number: "4242424242424242", expiry: "04/27", code: "000", sites: ["villaolivar.es"])
    _ = try? model.saveCard(name: "Travel", number: "5555555555554444", expiry: "11/28", code: "000", sites: ["iberia.com", "renfe.com"])
    let cards = arguments.contains("--cards")
    _ = try? model.saveAddress(label: "Home", lines: VaultAddress.Lines(name: "Marta Ruiz", street: "Calle Larios 7", postalCode: "29005", city: "Málaga", country: "Spain"))
    _ = try? model.saveAddress(label: "Office", lines: VaultAddress.Lines(street: "Paseo de la Farola 12", city: "Málaga"))
    window.contentView = NSHostingView(rootView: SettingsView(startOn: .vault, showsCards: cards, showsAddresses: arguments.contains("--addresses")).environment(model))
} else if arguments.contains("--island") {
    // A notch the size of a 14-inch MacBook Pro's: folded, open, and opened by itself for one reply.
    // With --approval, the step waiting on the person is answered in place; --quiet, nobody works.
    let notch = CGSize(width: 185, height: 32)
    if !arguments.contains("--quiet") {
        for agent in demo.agents.dropFirst(3) { model.markRead(agent.id) }
    } else {
        for agent in demo.agents { model.markRead(agent.id) }
    }
    let size = IslandView.panelSize(notch: notch)
    window.setContentSize(NSSize(width: size.width + 60, height: 860))
    let island = { (hovering: Bool, notice: UUID?, height: CGFloat) in
        IslandView(notch: notch, hovering: hovering, notice: notice) {}
            .frame(width: size.width, height: height)
    }
    window.contentView = NSHostingView(rootView: VStack(spacing: 20) {
        island(false, nil, 60)
        island(true, nil, 420)
        island(false, demo.agents[1].id, 180)
    }.padding(30).background(Color(white: 0.35)).environment(model))
} else if arguments.contains("--mention-card") {
    // The card an @mention opens, on its own: the popover is a window of its own.
    window.setContentSize(NSSize(width: 300, height: 200))
    window.contentView = NSHostingView(rootView: TeammateCard(id: demo.agents[1].id)
        .background(Color(nsColor: .windowBackgroundColor)).padding(20).environment(model))
} else if arguments.contains("--desktop-overlay"), let agent = model.agent(selected) {
    let isPreview = arguments.contains("--preview")
    let target = DesktopTarget(
        app: DesktopAppInstance(appName: "Notes", bundleID: "com.apple.Notes", processID: 4100),
        window: DesktopWindowID(windowID: "win-a", title: "Meeting Notes")
    )
    let generation = DesktopSnapshotGeneration(backend: .nativeAX, snapshotID: "n1", sequence: 1, capturedAt: now)
    let overlay = DesktopOverlayTarget(
        agentID: agent.id,
        mode: isPreview ? .preview : .guide,
        target: target,
        generation: generation,
        controlRef: "e1",
        controlLabel: isPreview ? "textfield “Title”" : "button “Save”",
        bounds: DesktopRect(x: 40, y: 40, width: isPreview ? 220 : 96, height: 34),
        proposedValue: isPreview ? "Q2 Planning" : nil,
        caption: isPreview ? "Rename note title" : "Click Save to store your notes",
        conditional: false
    )
    window.setContentSize(NSSize(width: 440, height: 180))
    window.contentView = NSHostingView(
        rootView: DesktopOverlayView(
            overlay: overlay,
            agent: agent,
            highlightSize: CGSize(width: overlay.bounds.width, height: overlay.bounds.height)
        )
        .padding(24)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(model)
    )
} else if let liveState = value(after: "--live") {
    model.setComputerUse(true)
    final class SnapshotLiveListener: LiveListening, @unchecked Sendable {
        let shouldDeny: Bool
        var emit: (@Sendable (LiveAudioEvent) -> Void)?
        init(shouldDeny: Bool = false) { self.shouldDeny = shouldDeny }
        func start(locale: Locale, endpointingPause: TimeInterval, onEvent: @escaping @Sendable (LiveAudioEvent) -> Void) async throws {
            if shouldDeny { throw CallError.notAllowed("the microphone") }
            emit = onEvent
        }
        func setMuted(_ muted: Bool) {}
        func setOutputDucking(_ active: Bool) {}
        func stop() { emit = nil }
    }
    struct SnapshotLauncher: LiveAppLaunching {
        let frontApp: DesktopAppInstance
        func installedApps() -> [InstalledAppRecord] {
            [
                InstalledAppRecord(bundleID: "com.apple.Safari", displayName: "Safari", localizedNames: ["Safari"], bundleURL: URL(fileURLWithPath: "/Applications/Safari.app"), isRunning: true, processID: 4242),
                InstalledAppRecord(bundleID: "com.apple.TextEdit", displayName: "TextEdit", localizedNames: ["TextEdit"], bundleURL: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), isRunning: true, processID: 4243),
            ]
        }
        func frontmostApp() -> DesktopAppInstance? { frontApp }
        func openOrFocus(query: String, confirmTimeout: TimeInterval) async -> LiveAppLaunchOutcome {
            .opened(app: installedApps()[0], coldStart: false, confirmedFrontmost: true, dispatchMs: 12, confirmMs: 18)
        }
    }
    let safariApp = DesktopAppInstance(appName: "Safari", bundleID: "com.apple.Safari", processID: 4242)
    model.liveAppLauncher = SnapshotLauncher(frontApp: safariApp)

    if liveState == "popover" {
        window.setContentSize(NSSize(width: 420, height: 640))
        window.contentView = NSHostingView(rootView: LiveSetupPopoverView(agentID: demo.agents[0].id, onDismiss: {})
            .environment(model))
    } else if liveState == "start" || liveState == "start-before" {
        let showSetup = (liveState == "start")
        let cardHeight: CGFloat = showSetup ? 760 : 470
        window.setContentSize(NSSize(width: 620, height: cardHeight))
        window.contentView = NSHostingView(
            rootView: QuickAskView(
                initialText: "",
                intendedApp: safariApp,
                initialDesktopMode: .guide,
                initialShowLiveSetup: showSetup,
                autofocus: false
            )
            .padding(24)
            .frame(width: 620, height: cardHeight, alignment: .top)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(model)
        )
    } else {
        let listener = SnapshotLiveListener(shouldDeny: liveState == "denied")
        model.makeLiveListener = { listener }
        if liveState != "closed" {
            let isFullLiveState = ["full-drive", "armed", "arm-request", "kill-switch", "paused"].contains(liveState)
            let snapshotPerms = isFullLiveState
                ? LivePermissions(
                    allowLocalAppLaunch: true,
                    allowLocalURLOpen: true,
                    allowSessionSafeDesktop: false,
                    allowSpokenOutput: true,
                    allowRemoteRealtimeAudio: false,
                    allowLiveVisionFrames: true,
                    allowFullLiveDrive: true,
                    allowLiveCameraFrames: true,
                    allowLiveTriggers: true,
                    allowArmedExternalActions: true
                )
                : LivePermissions()
            if isFullLiveState {
                final class SnapshotCamera: LiveCameraCapturing {
                    var isRunning: Bool { true }
                    func start(fps: Double, emitJPEGFrames: Bool, detectHandGestures: Bool, onEvent: @escaping @Sendable (LiveCameraEvent) -> Void) async throws {}
                    func stop() {}
                }
                final class SnapshotSound: LiveSoundTriggerDetecting {
                    func start(format: AVAudioFormat, onDetection: @escaping @Sendable (LiveTriggerDetection) -> Void) throws {}
                    func analyze(buffer: AVAudioPCMBuffer, at time: AVAudioTime) {}
                    func stop() {}
                }
                model.makeLiveCameraCapturer = { SnapshotCamera() }
                model.makeLiveSoundTriggerDetector = { SnapshotSound() }
            }
            model.startLive(for: selected, desktopMode: isFullLiveState ? .drive : .guide, permissions: snapshotPerms)
            let deadline = Date().addingTimeInterval(0.25)
            while Date() < deadline {
                if liveState == "denied", case .permissionDenied = model.liveSession?.micState { break }
                if liveState != "denied", model.liveSession?.micState == .listening { break }
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            switch liveState {
            case "full-drive":
                RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            case "armed":
                _ = model.armLiveAction(
                    trigger: .fingerSnap,
                    title: "Reply to Carlos",
                    payload: .openApp(query: "Mail"),
                    ttlSeconds: 120
                )
                RunLoop.main.run(until: Date().addingTimeInterval(0.06))
            case "arm-request":
                _ = model.armLiveAction(
                    trigger: .fingerSnap,
                    title: "Send the reply",
                    payload: .driveSequence(events: DriveKeyCombo.events(for: "cmd+shift+d") ?? [], summary: "Send the reply"),
                    isConfirmed: false
                )
                RunLoop.main.run(until: Date().addingTimeInterval(0.06))
            case "paused":
                model.toggleLiveDrivePause()
            case "kill-switch":
                model.triggerDriveKillSwitch(reason: .humanPointerInput)
                RunLoop.main.run(until: Date().addingTimeInterval(0.06))
            case "listening":
                model.submitLiveUtterance("Abre Safari")
                RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            case "working", "queued":
                model.submitLiveUtterance("Busca hoteles en Madrid")
                if liveState == "queued" {
                    model.submitLiveUtterance("Resume mis notas de hoy")
                    model.submitLiveUtterance("Dime qué tiempo hace")
                }
                let workDeadline = Date().addingTimeInterval(0.35)
                while Date() < workDeadline {
                    if model.liveSession?.workState.isBusy == true { break }
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                }
            case "island":
                model.submitLiveUtterance("Abre Safari")
                RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            case "interrupted":
                model.stopLiveTask(reason: "Stopped by voice (“Para”)")
            case "muted":
                model.toggleLiveMute()
            case "approval":
                model.submitLiveUtterance("Señálame la barra de direcciones")
                let waitDeadline = Date().addingTimeInterval(0.6)
                while Date() < waitDeadline {
                    if model.pendingApproval(of: selected) != nil { break }
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                }
            default:
                break
            }
        }
        if liveState == "island" {
            window.setContentSize(NSSize(width: 420, height: 240))
            let notch = CGSize(width: 185, height: 32)
            let island = { (hovering: Bool) in
                IslandView(notch: notch, hovering: hovering) {}
                    .frame(width: IslandView.panelSize(notch: notch).width, height: hovering ? 260 : 40)
            }
            window.contentView = NSHostingView(
                rootView: VStack(spacing: 24) { island(false); island(true) }
                    .padding(24)
                    .background(Color(white: 0.35))
                    .environment(model)
            )
        } else {
            window.setContentSize(NSSize(width: 452, height: 396))
            window.contentView = NSHostingView(
                rootView: LiveCapsuleView()
                    .padding(24)
                    .frame(width: 452, height: 396, alignment: .top)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .environment(model)
            )
        }
    }
} else if arguments.contains("--quick-ask") {
    let showDesktop = arguments.contains("--computer") || arguments.contains("--quick-ask-chat-only")
    if showDesktop {
        model.setComputerUse(true)
    }
    if arguments.contains("--desktop-error") {
        // Trigger a realistic microphone permission failure so Quick Ask shows its inline error + text fallback.
        final class DeniedMicListener: CallListening {
            func listen(level: @escaping @Sendable (Double) -> Void) async throws -> String? {
                throw CallError.notAllowed("the microphone")
            }
            func stop() {}
        }
        model.makeListener = { DeniedMicListener() }
        model.beginPushToTalk(
            for: selected,
            intendedApp: DesktopAppInstance(appName: "Safari", bundleID: "com.apple.Safari", processID: 4242),
            mode: .guide
        )
        let deadline = Date().addingTimeInterval(0.3)
        while Date() < deadline {
            if case .failed = model.pushToTalkState { break }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }
    let intendedApp = showDesktop && !arguments.contains("--quick-ask-chat-only")
        ? DesktopAppInstance(appName: "Safari", bundleID: "com.apple.Safari", processID: 4242)
        : nil
    let mode: DesktopMode? = showDesktop ? .guide : nil
    window.setContentSize(NSSize(width: 620, height: showDesktop ? 250 : 220))
    window.contentView = NSHostingView(
        rootView: QuickAskView(
            initialText: showDesktop ? "Show me where to export the booking PDF" : "@Fleet run the billing tests before lunch",
            intendedApp: intendedApp,
            initialDesktopMode: mode,
            autofocus: false
        )
        .padding(24)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(model)
    )
} else if arguments.contains("--chat-identity") {
    // --chat-identity: what opens under the name in a chat.
    window.setContentSize(NSSize(width: 320, height: 460))
    window.contentView = NSHostingView(rootView: ChatIdentityCard(agent: demo.agents[0], query: value(after: "--brain-query") ?? "", close: {})
        .background(Color(nsColor: .textBackgroundColor)).environment(model))
} else if arguments.contains("--table-reader") {
    window.setContentSize(NSSize(width: 880, height: 600))
    window.contentView = NSHostingView(rootView: TableReader(
        title: "Table", header: longTable.header + ["Score", "Status"],
        rows: zip(longTable.rows, [["82.4", "Needs review"], ["64", "Approved"], ["91.7", "Failed"], ["12.5", "Approved"], ["71.3", "Pending"]]).map { $0 + $1 },
        order: .constant(TableOrder()), query: value(after: "--table-query") ?? ""
    ) { AttributedString($0) })
} else if arguments.contains("--menu-bar") {
    window.setContentSize(NSSize(width: 300, height: 420))
    window.contentView = NSHostingView(rootView: MenuBarPanel {}.fixedSize().environment(model))
} else if arguments.contains("--google") {
    window.setContentSize(settingsSize)
    window.contentView = NSHostingView(rootView: SettingsView(startOn: .google, embedded: tallSettings).environment(model))
} else {
    let onboardingStep: Int? = arguments.contains("--onboarding")
        ? (value(after: "--onboarding-step").flatMap(Int.init) ?? 0)
        : nil
    let host = NSHostingView(
        rootView: ContentView(now: now, userName: "Marta Ruiz", draft: value(after: "--draft"), replying: arguments.contains("--reply"), profile: arguments.contains("--profile"),
            library: value(after: "--library-page").flatMap(LibraryView.Section.init(rawValue:)),
            updates: arguments.contains("--update-notice")
                ? [BrainUpdate(brain: .claudeCode, installed: "2.1.309", latest: "2.1.317"),
                   BrainUpdate(brain: .openCode, installed: "1.19.5", latest: "2.2.5")]
                : nil,
            onboardingStep: onboardingStep,
            palette: arguments.contains("--palette"),
            paletteQuery: value(after: "--palette-query"))
            .environment(\.avatarsStill, arguments.contains("--still"))
            .environment(\.stepsOpen, arguments.contains("--open"))
            .environment(model)
    )
    // As the app sets it: the window keeps its own size, the hosting view does not measure itself.
    host.sizingOptions = []
    window.contentView = host
}
// --onscreen: the window where it can be seen, for benches of animation. Offscreen, whether a
// Core Animation animation is live changes how the whole window is drawn, and the numbers flip.
if arguments.contains("--onscreen"), let screen = NSScreen.main {
    window.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - window.frame.width / 2, y: screen.visibleFrame.midY - window.frame.height / 2))
    // Above other windows and in every space, full-screen apps included, so it is drawn while it
    // is measured.
    window.level = .floating
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    NSApplication.shared.setActivationPolicy(.regular)
    NSApplication.shared.activate(ignoringOtherApps: true)
} else {
    window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
}
if !arguments.contains("--no-window") { window.orderFrontRegardless() }
if arguments.contains("--inspect-composer") {
    window.title = "Muster Composer QA"
    window.isReleasedWhenClosed = false
    window.makeKeyAndOrderFront(nil)
    app.run()
}
/// CPU seconds this process has used so far.
func cpu() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
}
/// Instructions this process has retired so far: the same on a fast or a slow core, and on
/// battery or not, so two runs compare where CPU time does not.
func instructions() -> Double {
    var info = rusage_info_v4()
    let read = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
    }
    return read == 0 ? Double(info.ri_instructions) : 0
}
// --idle-bench: CPU the open window uses over five seconds of doing nothing.
if arguments.contains("--idle-bench") {
    RunLoop.main.run(until: Date().addingTimeInterval(2))
    let before = cpu(), retired = instructions()
    RunLoop.main.run(until: Date().addingTimeInterval(5))
    // Whether the window server lists the window on screen: a bench of animation means something
    // only then. (NSWindow's occlusion state said "covered" for windows plainly in view.)
    let shown = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
        .contains { ($0[kCGWindowNumber as String] as? Int) == window.windowNumber }
    print(String(format: "idle-bench: %.1f%% of one core, %.2f G instructions, window %@", (cpu() - before) / 5 * 100, (instructions() - retired) / 1e9, shown ? "on screen" : "not on screen"))
    exit(0)
}
// --touch-bench: opening the chat, typing, moving the pointer over it and resizing the window,
// each in instructions, which do not depend on how busy the Mac is.
if arguments.contains("--touch-bench") {
    func settle(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    func measure(_ name: String, _ work: () -> Void) {
        let retired = instructions(), start = Date()
        work()
        print(String(format: "touch-bench %@: %.2f G, %.2f s", name, (instructions() - retired) / 1e9, Date().timeIntervalSince(start)))
    }
    settle(1.5)
    let other = demo.agents[1].id, first = demo.agents[0].id
    model.selectedAgentID = other
    settle(1)
    measure("open") { model.selectedAgentID = first; settle(1.5) }
    func field(_ view: NSView) -> NSTextView? {
        if let text = view as? NSTextView, text.isEditable { return text }
        return view.subviews.lazy.compactMap(field).first
    }
    if let content = window.contentView, let text = field(content) {
        window.makeFirstResponder(text)
        measure("type 40") { for _ in 0..<(arguments.contains("--more") ? 400 : 40) { text.insertText("a", replacementRange: NSRange(location: NSNotFound, length: 0)); settle(0.02) } }
    }
    measure("pointer 120") {
        for step in 0..<120 {
            let point = NSPoint(x: 380 + Double(step % 40) * 12, y: 180 + Double(step) * 4)
            if let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: step, clickCount: 0, pressure: 0) { window.sendEvent(event) }
            settle(0.016)
        }
    }
    measure("resize 30") {
        for step in 0..<30 { window.setContentSize(NSSize(width: 1180 - Double(step % 15) * 10, height: 760)); settle(0.02) }
    }
    exit(0)
}
// --scroll-bench: the chat scrolled from its end to its top and back, a step a frame, as a
// trackpad would; with --long N there is a page of rows to go through, and --views lists the
// AppKit views inside it.
if arguments.contains("--scroll-bench") {
    let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "scroll-bench")
    defer { ProcessInfo.processInfo.endActivity(awake) }
    RunLoop.main.run(until: Date().addingTimeInterval(1.5))
    @MainActor func scrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
    }
    // The conversation: the tallest scroll view right of the sidebar.
    guard let scroll = scrollViews(in: window.contentView!)
        .filter({ $0.convert($0.bounds, to: nil).minX > 200 })
        .max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }),
        let document = scroll.documentView else { print("scroll-bench: no scroll view"); exit(1) }
    let travel = max(0, document.frame.height - scroll.contentView.bounds.height)
    if arguments.contains("--views") {
        var kinds: [String: Int] = [:]
        func walk(_ v: NSView) { kinds[String(describing: type(of: v)), default: 0] += 1; v.subviews.forEach(walk) }
        walk(document)
        kinds.sorted { $0.value > $1.value }.prefix(12).forEach { print("VIEW", $0.value, $0.key) }
    }
    let steps = 240
    let start = Date(), used = cpu(), retired = instructions()
    for step in 0...steps {
        // Down to the top and back up, eased like a flick.
        let phase = Double(step) / Double(steps) * 2
        let y = travel * (phase <= 1 ? 1 - phase : phase - 1)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? y : travel - y))
        scroll.reflectScrolledClipView(scroll.contentView)
        RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 60))
    }
    let took = Date().timeIntervalSince(start)
    print(String(format: "scroll-bench: %.0f pt, %d frames in %.2f s, %.0f%% of one core, %.2f G instructions",
                  travel, steps, took, (cpu() - used) / took * 100, (instructions() - retired) / 1e9))
    exit(0)
}
// --stream-bench: how long the real window takes to take in a fast 1,200-word reply.
if arguments.contains("--stream-bench") {
    // A background process is napped by macOS, which stretches every short sleep; keep it awake.
    let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "stream-bench")
    defer { ProcessInfo.processInfo.endActivity(awake) }
    let start = Date(), used = cpu(), retired = instructions()
    // With --room the reply streams into the room's thread, the way a teammate answers there.
    if let room = model.room(model.selectedRoomID) {
        model.post("bench", to: room.id)
        while model.isBusy(room: room.id) { RunLoop.main.run(until: Date().addingTimeInterval(0.002)) }
    } else {
        model.send("bench", to: selected)
        while model.isStreaming(selected) { RunLoop.main.run(until: Date().addingTimeInterval(0.002)) }
    }
    let took = Date().timeIntervalSince(start)
    // The CPU is what warms the Mac: the share of one core the window spent taking it in.
    print(String(format: "stream-bench: %.2f s, %.0f%% of one core, %.2f G instructions (the provider alone needs 4.6 ms a word)",
                  took, (cpu() - used) / took * 100, (instructions() - retired) / 1e9))
    exit(0)
}

// Let SwiftUI lay out, load images and settle animations.
RunLoop.main.run(until: Date().addingTimeInterval(1.2))
// Change the brain after the settings panel has mounted, then outwait its draft save.
if arguments.contains("--switch-brain"),
   let provider = model.providers.first(where: { $0.name == "OpenAI" }) {
    model.selectBrain(for: selected, providerID: provider.id, model: "gpt-5.4-mini-2026-03-17")
    RunLoop.main.run(until: Date().addingTimeInterval(0.65))
}

WindowChrome.placeTrafficLights(in: window)
RunLoop.main.run(until: Date().addingTimeInterval(0.2))

let isPanel = ["--exchange", "--editor", "--settings", "--daytona-settings", "--remote-settings", "--mac-apps", "--vault", "--chat-apps", "--google", "--connectors", "--library", "--plus-menu", "--connector-editor", "--room-editor", "--memory", "--routines", "--routine-editor", "--x-settings"].contains { arguments.contains($0) }
let captured = isPanel ? window.contentView : window.contentView?.superview
guard let frameView = captured else {
    FileHandle.standardError.write(Data("could not render\n".utf8))
    exit(1)
}
// macOS 26 puts a glass pocket on a scroll view that meets the title bar. That layer does not
// paint into the bitmap, and it hides the page behind it. The chat's scroll view sits under a
// header, so it never gets one.
@MainActor func hideScrollPockets(_ view: NSView) {
    if String(describing: type(of: view)).contains("HostingScrollView") {
        func hide(_ subview: NSView) {
            let kind = String(describing: type(of: subview))
            if kind.contains("Pocket") || kind.contains("Backdrop") { subview.isHidden = true }
            subview.subviews.forEach(hide)
        }
        view.subviews.forEach(hide)
        return
    }
    view.subviews.forEach(hideScrollPockets)
}
hideScrollPockets(frameView)
guard let bitmap = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else { exit(1) }
frameView.cacheDisplay(in: frameView.bounds, to: bitmap)
try bitmap.representation(using: .png, properties: [:])!.write(to: output)
if showsContext, let use = model.contextUse[selected] { print("context: \(use.tokens) tokens, \(use.percent)%") }
// No job of the snapshot's outlives it.
model.shutdownJobs()
print("wrote \(output.path) (\(Int(size[0]))x\(Int(size[1])) pt, \(dark ? "dark" : "light"))")
