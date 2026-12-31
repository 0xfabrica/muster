import AppKit
import MusterCore
import SwiftUI

/// Minimal overview inside the teammate panel: About, Pull requests, Routines, Computer preview,
/// and concise activity/tools sections.
struct TeammateOverview: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    let isWorking: Bool
    let onEdit: () -> Void
    var onOpenComputer: () -> Void = {}
    var onReveal: (UUID) -> Void = { _ in }
    @State private var showsMemory = false
    @State private var showsRoutines = false
    @State private var editingRoutine: Routine?
    @State private var showsLibrary: LibraryView.Section?
    @State private var showsAllSkills = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PanelSection(title: "About") {
                    AboutCardRow(text: agent.role, onTap: onEdit)
                }

                let pullRequests = model.pullRequests(in: agent.id)
                if !pullRequests.isEmpty {
                    PanelSection(title: "Pull requests") {
                        ForEach(pullRequests.prefix(6)) { pr in
                            PanelPRRow(pr: pr) {
                                if pr.status == .waiting { onReveal(pr.messageID) }
                                else { NSWorkspace.shared.open(pr.url) }
                            }
                        }
                    }
                }

                PanelSection(title: "Routines", action: ("Manage", { showsRoutines = true })) {
                    let routines = model.routines(of: agent.id)
                    if routines.isEmpty {
                        Hint("None yet.")
                    } else {
                        ForEach(routines) { routine in
                            PanelRoutineRow(routine: routine, tint: agent.tint) { editingRoutine = routine }
                        }
                    }
                }

                PanelSection(title: "Computer") {
                    ComputerPreviewRow(
                        agent: agent,
                        isWorking: isWorking,
                        cloudComputer: model.daytonaComputers.first { $0.agentID == agent.id },
                        onOpen: onOpenComputer
                    )
                }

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

                let connectors = model.connectors(of: agent)
                let skills = model.skills(of: agent)
                if !connectors.isEmpty {
                    PanelSection(title: "Connectors", action: ("Add", { showsLibrary = .connectors })) {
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

                if !skills.isEmpty {
                    PanelSection(title: "Skills", action: ("Add", { showsLibrary = .skills })) {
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

                let files = model.recentFiles(of: agent.id)
                let git = model.gitStatuses[agent.id]
                if git != nil || !files.isEmpty || agent.projectURL != nil {
                    PanelSection(title: agent.projectURL?.lastPathComponent ?? "Files", action: ("Open", { openWorkspace() })) {
                        if let git, let project = agent.projectURL {
                            PanelRow(
                                symbol: "arrow.triangle.branch", title: git.branch,
                                detail: git.changes.isEmpty ? "Clean" : "\(git.changes.count) changed",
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
                            Hint("No files yet.")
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
                }

                PanelSection(title: "Memory") {
                    let own = model.memories(of: agent.id).count
                    let shared = model.crewMemories.count
                    PanelButtonRow(
                        symbol: "bookmark", title: "Saved",
                        value: own == 0 && shared == 0 ? "Empty" : "\(own) own · \(shared) shared"
                    ) { showsMemory = true }

                    let since = Calendar.current.date(byAdding: .day, value: -6, to: Calendar.current.startOfDay(for: .now)) ?? .now
                    let mine = model.usage.entries(since: since).filter { $0.agentID == agent.id }
                    let tokens = mine.reduce(0) { $0 + $1.usage.total }
                    let answers = mine.reduce(0) { $0 + $1.requests }
                    PanelButtonRow(
                        symbol: "chart.bar", title: "This week",
                        value: answers == 0 ? "0 tokens" : "\(UsageSettings.short(tokens))"
                    ) {
                        NotificationCenter.default.post(name: .musterShowSettings, object: nil, userInfo: ["tab": SettingsView.Tab.usage.rawValue])
                    }
                    if let use = model.contextUse[agent.id] {
                        ContextRow(use: use)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 20)
        }
        .scrollIndicators(.never)
        .sheet(isPresented: $showsMemory) { MemorySheet(agent: agent) }
        .sheet(isPresented: $showsRoutines) { RoutinesSheet(agent: agent) }
        .sheet(item: $editingRoutine) { RoutineEditor(routine: $0) }
        .onChange(of: showsLibrary) { _, section in
            guard let section else { return }
            NotificationCenter.default.post(name: .musterShowLibrary, object: nil, userInfo: ["section": section.rawValue])
            showsLibrary = nil
        }
        .task(id: "\(agent.project ?? "")-\(model.messages(for: agent.id).count)-\(isWorking)") {
            await model.refreshGit(for: agent.id)
        }
    }

    static func label(for code: String) -> String {
        switch code {
        case "??", "A": "New"
        case "D": "Deleted"
        case "R": "Renamed"
        default: "Changed"
        }
    }

    private func openWorkspace() {
        guard let space = model.localWorkspace(for: agent.id) else { return }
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

private struct AboutCardRow: View {
    let text: String
    let onTap: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: onTap) {
            Text(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Add a description" : text)
                .font(Theme.Conversation.detail)
                .foregroundStyle(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Theme.tertiary : Theme.text)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Theme.hover.shown(when: hovering))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help("Edit description")
    }
}

/// Compact Computer preview card with a mini screen thumbnail; tapping opens the Computer view.
private struct ComputerPreviewRow: View {
    @Environment(\.colorScheme) private var scheme
    let agent: Agent
    let isWorking: Bool
    let cloudComputer: DaytonaComputer?
    let onOpen: () -> Void
    @State private var hovering = false

    private var statusText: String {
        if let cloud = cloudComputer {
            return cloud.status.lowercased() == "running" ? "Active" : cloud.status.capitalized
        }
        return isWorking ? "Active" : "Asleep"
    }

    private var isActive: Bool {
        cloudComputer?.status.lowercased() == "running" || isWorking
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(cloudComputer == nil ? "Workspace" : "Cloud Computer")
                        .font(Theme.Conversation.name)
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(statusText)
                        .font(Theme.smallDetail)
                        .foregroundStyle(isActive ? Theme.tint(.sage) : Theme.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                screenThumbnail
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Theme.hover.shown(when: hovering))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help("Open computer")
    }

    private var screenThumbnail: some View {
        let accent = Theme.avatarColor(agent.tint, finish: agent.resolvedFinish)
        return ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: isActive
                            ? [accent.opacity(scheme == .dark ? 0.34 : 0.22), accent.opacity(scheme == .dark ? 0.14 : 0.08)]
                            : [Theme.raised, Theme.hover],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Theme.hairlineStrong, lineWidth: 0.75)
                )
            AgentAvatar(agent: agent, size: 20, gaze: .zero)
                .saturation(isActive ? 1 : 0)
                .opacity(isActive ? 0.95 : 0.45)
        }
        .overlay(alignment: .topTrailing) {
            if !isActive {
                Text("z")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Theme.tertiary)
                    .padding(.top, 3)
                    .padding(.trailing, 5)
            }
        }
        .frame(width: 56, height: 34)
    }
}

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
            Text("\(use.percent)%")
                .font(Theme.rowDetail.monospacedDigit())
                .foregroundStyle(Theme.tertiary)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 36)
    }
}

private struct PanelRoutineRow: View {
    let routine: Routine
    let tint: Tint
    let onEdit: () -> Void
    @State private var hovering = false

    private var schedule: String {
        routine.schedule.kind == .once ? TimeLabels().upcoming(routine.nextRun) : routine.schedule.summary
    }

    var body: some View {
        HStack(spacing: Theme.Conversation.panelActionGap) {
            Button(action: onEdit) {
                HStack(spacing: Theme.Conversation.routineGap) {
                    Image(systemName: routine.enabled ? "clock" : "pause.circle")
                        .font(Theme.Glyph.panelRow)
                        .foregroundStyle(routine.enabled ? Theme.tint(routine.dryRun ? .amber : .sage) : Theme.tertiary)
                        .frame(width: Theme.Conversation.routineIcon)
                    VStack(alignment: .leading, spacing: Theme.Conversation.routineLineGap) {
                        Text(routine.title)
                            .font(Theme.Conversation.name)
                            .foregroundStyle(routine.enabled || hovering ? Theme.text : Theme.secondary)
                        HStack(spacing: Theme.Conversation.panelActionGap) {
                            if routine.dryRun {
                                Text("Dry run")
                                    .font(Theme.tag)
                                    .foregroundStyle(Theme.tint(.amber))
                                    .fixedSize()
                            }
                            Text(routine.enabled ? schedule : "Paused")
                                .font(Theme.smallDetail)
                                .foregroundStyle(Theme.secondary)
                        }
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: Theme.Conversation.routineHeight)
                .padding(.leading, Theme.Conversation.inset)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .onHover { hovering = $0 }
            .help("Edit \(routine.title)")
            .accessibilityHint("Edit routine")

            RoutineSwitch(routine: routine)
                .tint(Theme.tint(tint))
                .padding(.trailing, Theme.Conversation.inset)
        }
        .background(Theme.hover.shown(when: hovering))
        .animation(Theme.quick, value: hovering)
    }
}

private struct PanelPRRow: View {
    let pr: TrackedPR
    let action: () -> Void
    @State private var hovering = false

    private var symbol: String {
        switch pr.status {
        case .merged: "arrow.triangle.merge"
        case .closed, .denied: "xmark.circle"
        case .waiting, .open, .approved: "arrow.triangle.pull"
        }
    }

    private var tint: Color {
        switch pr.status {
        case .merged: Theme.tint(.iris)
        case .waiting: Theme.tint(.amber)
        case .open, .approved: Theme.tint(.sage)
        case .closed, .denied: Theme.tertiary
        }
    }

    private var statusText: String {
        switch pr.status {
        case .merged: "Merged"
        case .waiting: "Waiting"
        case .approved: "Approved"
        case .open: "Open"
        case .closed: "Closed"
        case .denied: "Denied"
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Conversation.routineGap) {
                Image(systemName: symbol)
                    .font(Theme.Glyph.panelRow)
                    .foregroundStyle(tint)
                    .frame(width: Theme.Conversation.routineIcon)
                VStack(alignment: .leading, spacing: Theme.Conversation.routineLineGap) {
                    Text(pr.title)
                        .font(Theme.Conversation.name)
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text("\(statusText) · #\(pr.number)")
                        .font(Theme.smallDetail.monospacedDigit())
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(Theme.Glyph.chevron)
                    .foregroundStyle(hovering ? Theme.secondary : Theme.tertiary)
            }
            .frame(minHeight: Theme.Conversation.routineHeight)
            .padding(.horizontal, Theme.Conversation.inset)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .background(Theme.hover.shown(when: hovering))
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help(pr.status == .waiting ? "Jump to #\(pr.number)" : "Open #\(pr.number) on GitHub")
    }
}
