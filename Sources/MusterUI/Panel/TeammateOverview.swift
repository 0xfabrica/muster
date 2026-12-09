import AppKit
import MusterCore
import SwiftUI

/// The teammate at a glance: who it is, what it runs on, what it repeats, which apps and skills
/// it has, and the files it worked on last.
struct TeammateOverview: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    let isWorking: Bool
    let onEdit: () -> Void
    var onReveal: (UUID) -> Void = { _ in }
    @State private var showsMemory = false
    @State private var showsRoutines = false
    @State private var showsLibrary: LibraryView.Section?
    @State private var showsAllSkills = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header

                let pinned = model.pinnedMessages(in: agent.id)
                if !pinned.isEmpty {
                    PanelSection(title: "Pinned") {
                        ForEach(pinned.prefix(6)) { message in
                            Button { onReveal(message.id) } label: {
                                PanelRow(
                                    symbol: "pin.fill",
                                    title: message.preview,
                                    detail: TimeLabels().short(message.createdAt, now: .now),
                                    tint: Theme.tint(.amber),
                                    truncation: .tail
                                )
                            }
                            .buttonStyle(PressableStyle())
                            .clickable()
                            .help("Jump to pinned message")
                        }
                    }
                }

                // What it will do on its own next: its check-in and its soonest run, at a clock
                // time, so the panel has nothing to count down.
                let upcoming = model.comingUp(for: agent.id)
                if !upcoming.isEmpty {
                    PanelSection(title: "Coming up") {
                        ForEach(upcoming, id: \.title) { item in
                            PanelRow(
                                symbol: item.kind == .checkIn ? "waveform.path.ecg" : item.kind == .wakeUp ? "arrow.uturn.backward" : "clock",
                                title: item.title,
                                detail: TimeLabels().upcoming(item.at),
                                tint: Theme.tint(agent.tint)
                            )
                        }
                    }
                }

                // Long commands it started in the background, running first (ADR 0038).
                let jobs = model.jobs.jobs(for: agent.id).sorted { $0.isRunning && !$1.isRunning }
                if !jobs.isEmpty {
                    PanelSection(
                        title: "Jobs",
                        action: jobs.contains { !$0.isRunning } ? ("Clear", { model.jobs.clearEnded(for: agent.id) }) : nil
                    ) {
                        ForEach(jobs) { job in
                            PanelRow(
                                symbol: "terminal",
                                title: job.command,
                                detail: job.isRunning ? "Running" : job.ending,
                                tint: job.isRunning ? Theme.tint(.sage) : Theme.tertiary,
                                monospaced: true
                            ) {
                                if job.isRunning {
                                    Button("Stop") { model.stopJob(job.id) }
                                        .buttonStyle(.textLink)
                                        .font(Theme.control)
                                }
                            }
                            .help("\(job.id) · \(job.command)")
                        }
                    }
                }

                PanelSection(title: "Routines", action: ("Manage", { showsRoutines = true })) {
                    let routines = model.routines(of: agent.id)
                    if routines.isEmpty {
                        Hint("Ask “every morning at 8…” and it repeats on its own.")
                    } else {
                        ForEach(routines) { routine in
                            let schedule = !routine.enabled ? "Paused"
                                : routine.schedule.kind == .once ? TimeLabels().upcoming(routine.nextRun)
                                : routine.schedule.summary
                            PanelRow(
                                symbol: routine.enabled ? "clock" : "pause.circle",
                                title: routine.title,
                                subtitle: schedule,
                                detail: nil,
                                tint: routine.dryRun && routine.enabled ? Theme.tint(.amber) : routine.enabled ? Theme.tint(.sage) : Theme.tertiary,
                                truncation: .tail
                            ) {
                                if routine.dryRun && routine.enabled {
                                    Text("Dry run")
                                        .font(Theme.tag)
                                        .foregroundStyle(Theme.tint(.amber))
                                        .padding(.horizontal, 6)
                                        .frame(height: 18)
                                        .background(Theme.tint(.amber).opacity(0.14), in: Capsule())
                                }
                            }
                        }
                    }
                }

                PanelSection(title: "Connectors", action: ("Add", { showsLibrary = .connectors })) {
                    let connectors = model.connectors(of: agent)
                    if connectors.isEmpty {
                        Hint("Give \(agent.name) an app from the library.")
                    } else {
                        ForEach(connectors) { connector in
                            PanelRow(
                                title: connector.name,
                                detail: agent.connectors.first(where: { $0.connectorID == connector.id })?.allowsReadOnly == true ? "Reads freely" : nil
                            ) {
                                EmptyView()
                            } icon: {
                                ConnectorIcon(connector: connector, size: 20)
                            }
                        }
                    }
                }

                let skills = model.skills(of: agent)
                if !skills.isEmpty {
                    PanelSection(title: "Skills", action: ("Add", { showsLibrary = .skills })) {
                        // A long list folds: the first few, then the rest on request.
                        let shown = showsAllSkills ? skills : Array(skills.prefix(5))
                        ForEach(shown) { skill in
                            PanelRow(symbol: "book.closed", title: skill.name, detail: nil, tint: Theme.secondary)
                                .help(skill.summary)
                        }
                        if skills.count > 5 {
                            PanelButtonRow(title: showsAllSkills ? "Show fewer" : "Show all \(skills.count)") {
                                withAnimation(Theme.settle) { showsAllSkills.toggle() }
                            }
                        }
                    }
                }

                PanelSection(title: agent.projectURL?.lastPathComponent ?? "Files", action: ("Open", { openWorkspace() })) {
                    let files = model.recentFiles(of: agent.id)
                    if let git = model.gitStatuses[agent.id], let project = agent.projectURL {
                        PanelRow(
                            symbol: "arrow.triangle.branch", title: git.branch,
                            detail: git.changes.isEmpty ? "Nothing changed" : "\(git.changes.count) changed",
                            tint: Theme.secondary
                        )
                        ForEach(git.changes.prefix(6), id: \.path) { change in
                            Button { NSWorkspace.shared.open(project.appendingPathComponent(change.path)) } label: {
                                PanelRow(
                                    symbol: symbol(for: project.appendingPathComponent(change.path)),
                                    title: (change.path as NSString).lastPathComponent,
                                    detail: Self.label(for: change.code),
                                    tint: Theme.tertiary
                                )
                            }
                            .buttonStyle(PressableStyle())
                            .help(change.path)
                        }
                    } else if files.isEmpty {
                        Hint("What \(agent.name) writes lands here.")
                    } else {
                        ForEach(files, id: \.self) { file in
                            Button { NSWorkspace.shared.open(file) } label: {
                                PanelRow(symbol: symbol(for: file), title: file.lastPathComponent, detail: nil, tint: Theme.tertiary)
                            }
                            .buttonStyle(PressableStyle())
                            .help(file.path)
                        }
                    }
                }

                PanelSection(title: "Memory and usage") {
                    let own = model.memories(of: agent.id).count
                    let shared = model.crewMemories.count
                    PanelButtonRow(
                        symbol: "bookmark", title: "Memory",
                        value: own == 0 && shared == 0 ? "Nothing kept" : "\(own) own · \(shared) shared"
                    ) { showsMemory = true }

                    let since = Calendar.current.date(byAdding: .day, value: -6, to: Calendar.current.startOfDay(for: .now)) ?? .now
                    let mine = model.usage.entries(since: since).filter { $0.agentID == agent.id }
                    let tokens = mine.reduce(0) { $0 + $1.usage.total }
                    let answers = mine.reduce(0) { $0 + $1.requests }
                    PanelButtonRow(
                        symbol: "chart.bar", title: "This week",
                        value: answers == 0 ? "No tokens yet" : "\(UsageSettings.short(tokens)) tokens"
                    ) {
                        NotificationCenter.default.post(name: .musterShowSettings, object: nil, userInfo: ["tab": SettingsView.Tab.usage.rawValue])
                    }
                    // How full this conversation's context was at the last request (ADR 0039).
                    if let use = model.contextUse[agent.id] {
                        ContextRow(use: use)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 20)
        }
        .scrollIndicators(.never)
        .sheet(isPresented: $showsMemory) { MemorySheet(agent: agent) }
        .sheet(isPresented: $showsRoutines) { RoutinesSheet(agent: agent) }
        // The library opens as its own page in the window, like Settings.
        .onChange(of: showsLibrary) { _, section in
            guard let section else { return }
            NotificationCenter.default.post(name: .musterShowLibrary, object: nil, userInfo: ["section": section.rawValue])
            showsLibrary = nil
        }
        // Git changes when the teammate edits, so look again whenever the conversation moves.
        .task(id: "\(agent.project ?? "")-\(model.messages(for: agent.id).count)-\(isWorking)") {
            await model.refreshGit(for: agent.id)
        }
    }

    /// Face, name, job and brain, centred; editing lives in the Settings tab above.
    private var header: some View {
        VStack(spacing: 6) {
            AgentAvatar(agent: agent, size: 76, mood: isWorking ? .working : .idle)
                .padding(.bottom, 4)
            Text(agent.name)
                .font(Theme.panelName)
                .foregroundStyle(Theme.text)
            if !agent.role.isEmpty {
                Text(agent.role)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center)
            }
            let provider = model.provider(agent.providerID)
            HStack(spacing: 5) {
                if let brand = provider?.brand, let mark = BrandImages.menuImage(for: brand, side: 11) {
                    Image(nsImage: mark).renderingMode(mark.isTemplate ? .template : .original)
                }
                Text(ModelName.display(agent.model))
            }
            .font(Theme.smallDetail)
            .foregroundStyle(Theme.tertiary)
            .help(provider.map { "\(agent.model) via \($0.name)" } ?? agent.model)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }

    /// Git's short codes in words.
    static func label(for code: String) -> String {
        switch code {
        case "??", "A": "New"
        case "D": "Deleted"
        case "R": "Renamed"
        default: "Changed"
        }
    }

    private func openWorkspace() {
        let space = model.workspace(for: agent.id)
        try? space.prepare()
        NSWorkspace.shared.open(space.root)
    }

    private func symbol(for file: URL) -> String {
        switch file.pathExtension.lowercased() {
        case "md", "txt": "doc.text"
        case "csv", "xlsx", "numbers": "tablecells"
        case "png", "jpg", "jpeg", "gif", "svg", "webp": "photo"
        case "pdf": "doc.richtext"
        case "json", "swift", "js", "ts", "py", "sh", "html", "css": "chevron.left.forwardslash.chevron.right"
        default: "doc"
        }
    }
}

/// How full the conversation's context is: a thin bar and the share of the window.
private struct ContextRow: View {
    let use: ContextUse

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "gauge.with.dots.needle.33percent")
                .font(Theme.Glyph.panelRow)
                .foregroundStyle(Theme.secondary)
                .frame(width: 18)
            Text("Context")
                .font(Theme.rowTitle)
                .foregroundStyle(Theme.text)
            Spacer(minLength: 6)
            Capsule()
                .fill(Theme.hairlineStrong)
                .frame(width: 56, height: 4)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(use.share >= ContextBudget.warnAt ? Theme.tint(.amber) : Theme.secondary)
                        .frame(width: 56 * min(use.share, 1), height: 4)
                }
            Text("\(use.percent)% of \(UsageSettings.short(use.window))")
                .font(Theme.rowDetail.monospacedDigit())
                .foregroundStyle(Theme.tertiary)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 36)
    }
}
