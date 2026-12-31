import AppKit
import MusterCore
import SwiftUI

/// The crew around the camera: a black band that grows out of the notch, Muster's face on the
/// left wing and the teammate that matters most right now on the right. It is for when the person
/// is in another app: hovering opens who needs them, who is at it and on what step, and who has
/// answered; an answer or a question that comes meanwhile opens it by itself for a moment. It never
/// takes the keyboard (ADR 0074). Only on screens with a notch.
@MainActor
public final class NotchIsland {
    public static let key = "showsNotchIsland"

    /// On unless the person switched it off in Settings.
    public static var isShown: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    private let model: AppModel
    private let onOpen: () -> Void
    private var panel: NSPanel?
    private var observers: [NSObjectProtocol] = []

    public init(model: AppModel, onOpen: @escaping () -> Void) {
        self.model = model
        self.onOpen = onOpen
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        // Every write to the app's defaults posts this (a window moved, a tab picked), so only a
        // change to the island's own switch does anything.
        observers.append(center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, Self.isShown != self.shown else { return }
                self.refresh()
            }
        })
        refresh()
    }

    /// The notch on the screen that has one, in screen coordinates.
    static func notch() -> (screen: NSScreen, rect: NSRect)? {
        for screen in NSScreen.screens where screen.safeAreaInsets.top > 0 {
            guard let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else { continue }
            let height = screen.safeAreaInsets.top
            let rect = NSRect(x: left.maxX, y: screen.frame.maxY - height, width: right.minX - left.maxX, height: height)
            return (screen, rect)
        }
        return nil
    }

    /// Whether the island was showing at the last refresh.
    private var shown = false
    /// The notch the island was last built for; the view is built again only for another one.
    private var builtFor: NSRect?

    private func refresh() {
        shown = Self.isShown
        guard Self.isShown, let notch = Self.notch() else {
            panel?.orderOut(nil)
            return
        }
        let size = IslandView.panelSize(notch: notch.rect.size)
        let frame = NSRect(
            x: notch.rect.midX - size.width / 2,
            // The panel hangs below the notch: its top meets the screen's top edge.
            y: notch.rect.maxY - size.height,
            width: size.width,
            height: size.height
        )
        let panel = panel ?? makePanel()
        if builtFor?.size != notch.rect.size || panel.contentView == nil {
            panel.contentView = NSHostingView(rootView: IslandView(notch: notch.rect.size, onOpen: onOpen).environment(model))
            builtFor = notch.rect
        }
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        self.panel = panel
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // Above the menu bar, on every space, and never part of Mission Control or Command-Tab.
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        return panel
    }
}

/// What the island shows. The panel keeps its room all the time and the band grows inside it, so
/// nothing around it moves; clicks outside the band go through. Public for `MusterSnapshot`.
public struct IslandView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let notch: CGSize
    let onOpen: () -> Void
    @State private var hovering: Bool
    @State private var hoverTask: Task<Void, Never>?
    /// The teammate whose answer or question just came while the person was in another app.
    @State private var notice: UUID?
    /// The teammate that just finished, shown as a check for a moment.
    @State private var finished: Agent?

    public init(notch: CGSize, hovering: Bool = false, notice: UUID? = nil, onOpen: @escaping () -> Void) {
        self.notch = notch
        self.onOpen = onOpen
        _hovering = State(initialValue: hovering)
        _notice = State(initialValue: notice)
    }

    /// How far each wing reaches past the notch at rest.
    public static let wing: CGFloat = 38
    /// How far the wings open while the crew works.
    public static let openWing: CGFloat = 60

    /// The room the island may take: its widest and its tallest.
    public static func panelSize(notch: CGSize) -> CGSize {
        CGSize(width: max(Theme.Island.width, notch.width + openWing * 2), height: notch.height + Theme.Island.tallest)
    }

    /// Someone speaking to Live, dictating, or a teammate in another app: the line with its own buttons.
    private func hasSession(_ agent: Agent) -> Bool {
        if model.liveSession != nil || model.hasActiveDesktopSessions || model.activeDesktopApps[agent.id] != nil { return true }
        if case .listening = model.pushToTalkState { return true }
        return false
    }

    /// Opening waits a beat, so crossing to the menu bar does not open it; closing waits longer.
    private func hover(_ inside: Bool) {
        hoverTask?.cancel()
        hoverTask = Task { @MainActor in
            try? await Task.sleep(for: inside ? Theme.Island.openDelay : Theme.Island.closeDelay)
            guard !Task.isCancelled else { return }
            hovering = inside
            if inside { notice = nil }
        }
    }

    /// Only when Muster is not in front: there, the chat itself says it.
    private func tell(_ id: UUID) {
        guard !NSApplication.shared.isActive, !hovering else { return }
        notice = id
    }

    private func open(_ update: CrewUpdate) {
        if let room = update.roomID { model.selectedRoomID = room } else { model.selectedAgentID = update.agentID }
        notice = nil
        hovering = false
        onOpen()
    }

    /// Whoever waits for the person, else whoever has Live active, else whoever works, else whoever has news, else the open chat.
    private var focus: Agent? {
        let agents = model.agents
        return agents.first { model.isWaitingForApproval($0.id) }
            ?? model.liveSession.flatMap { model.agent($0.agentID) }
            ?? workers.first
            ?? agents.first { model.unreadCount($0.id) > 0 }
            ?? model.agent(model.selectedAgentID ?? UUID())
            ?? agents.first
    }

    private func status(of agent: Agent) -> (text: String, tint: Color) {
        if let live = model.liveSession, live.agentID == agent.id {
            let appSuffix = live.activeAppName.map { " · \($0)" } ?? ""
            if model.isWaitingForApproval(agent.id) {
                return ("Live · \(agent.name)\(appSuffix) · approval needed", Theme.tint(.amber))
            }
            if live.micState == .muted {
                return ("Live · Muted\(appSuffix)", .white.opacity(0.75))
            }
            if case let .permissionDenied(reason) = live.micState {
                return ("Live · \(reason)", Theme.danger)
            }
            if live.workState.isBusy {
                return ("Live · \(live.workState.summary)", Theme.tint(agent.tint))
            }
            return ("Live · \(live.micState.label)\(appSuffix)", Theme.tint(agent.tint))
        }
        if case let .listening(listeningAgentID, targetApp, mode, _) = model.pushToTalkState,
           listeningAgentID == agent.id {
            let appLabel = targetApp.map { " · \($0.appName)" } ?? ""
            let modeLabel = mode.map { " (\($0.displayName))" } ?? ""
            return ("Listening for \(agent.name)\(appLabel)\(modeLabel)…", Theme.tint(agent.tint))
        }
        if let app = model.activeDesktopApps[agent.id] {
            let modeName = model.desktopMode(for: agent.id)?.displayName ?? "Other apps"
            if model.isWaitingForApproval(agent.id) {
                return ("\(agent.name) · \(app) (\(modeName)) · waiting", Theme.tint(.amber))
            }
            return ("\(agent.name) · \(app) (\(modeName))", Theme.tint(agent.tint))
        }
        if model.isWaitingForApproval(agent.id) { return ("\(agent.name) is waiting for you", Theme.tint(.amber)) }
        if model.isStreaming(agent.id) { return ("\(agent.name) is working…", Theme.tint(agent.tint)) }
        if let room = model.roomSpeakers.first(where: { $0.value == agent.id }).flatMap({ model.room($0.key) }) {
            return ("\(agent.name) is talking in \(room.name)…", Theme.tint(agent.tint))
        }
        let unread = model.unreadCount(agent.id)
        if unread > 0 { return (unread == 1 ? "\(agent.name) has a new reply" : "\(agent.name) has \(unread) new replies", .white) }
        return ("All quiet", .white.opacity(0.7))
    }

    /// Every teammate at work right now, in a chat or holding the floor in a room, in the order
    /// of the sidebar.
    private var workers: [Agent] {
        let speaking = Set(model.roomWriters.values.joined()).union(model.roomSpeakers.values)
        return model.agents.filter { model.isStreaming($0.id) || speaking.contains($0.id) }
    }

    public var body: some View {
        let agent = focus
        let liveSession = model.liveSession
        let liveListening = liveSession?.micState == .listening
        let waiting = agent.map { model.isWaitingForApproval($0.id) } ?? false
        let working = agent.map { model.isStreaming($0.id) || (liveSession?.agentID == $0.id && liveSession?.workState.isBusy == true) } ?? false
        let busy = workers
        let tint = liveSession.flatMap { model.agent($0.agentID) }.map { Theme.tint($0.tint) }
            ?? busy.first.map { Theme.tint($0.tint) }
            ?? .white
        let expanded = (hovering || notice != nil) && agent != nil
        // The wings open while the crew works or Live listens, to make room for what it is doing.
        let wing = (busy.isEmpty && !liveListening && finished == nil) ? Self.wing : Self.openWing
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 7) {
                    Image(nsImage: MenuBarIcon.image(attention: false))
                        .renderingMode(.template)
                        .foregroundStyle(.white)
                    if !busy.isEmpty || liveListening {
                        ActivityBars(tint: tint, moving: !reduceMotion)
                            .transition(.scale(scale: 0.4).combined(with: .opacity))
                    } else if liveSession?.micState == .muted {
                        Image(systemName: "mic.slash.fill")
                            .font(Theme.Glyph.meta)
                            .foregroundStyle(.white.opacity(0.65))
                    }
                }
                .frame(width: wing)
                Spacer(minLength: notch.width)
                ZStack {
                    if let done = finished, busy.isEmpty, !waiting {
                        DoneMark(tint: Theme.tint(done.tint))
                            .transition(.scale(scale: 0.5).combined(with: .opacity))
                    } else if let agent {
                        HStack(spacing: 5) {
                            AgentAvatar(
                                agent: agent,
                                size: 20,
                                mood: working ? .working : .idle,
                                gaze: waiting ? CGPoint(x: 0, y: -0.8) : nil
                            )
                            .overlay(alignment: .topTrailing) {
                                if waiting || (!working && model.unreadCount(agent.id) > 0) {
                                    PulseDot(color: waiting ? Theme.tint(.amber) : .white, pulsing: waiting && !reduceMotion)
                                        .offset(x: 2, y: -1)
                                }
                            }
                            if busy.count > 1 {
                                Text("+\(busy.count - 1)")
                                    .font(Theme.count)
                                    .foregroundStyle(.white.opacity(0.75))
                                    .transition(.opacity)
                            }
                        }
                        .transition(.opacity)
                    }
                }
                .frame(width: wing)
            }
            .frame(height: notch.height)
            // A light that runs along the band's lower edge while anyone works.
            .overlay(alignment: .bottom) {
                if !busy.isEmpty {
                    WorkingSweep(tint: tint, moving: !reduceMotion)
                        .padding(.horizontal, 12)
                        .transition(.opacity)
                }
            }

            if expanded, let agent {
                VStack(alignment: .leading, spacing: 0) {
                    if hovering, hasSession(agent) { sessionLine(agent) }
                    IslandList(only: hovering ? nil : notice, onOpen: open)
                    if hovering { IslandFooter() }
                }
                .padding(.horizontal, Theme.Island.inset)
                .padding(.bottom, Theme.Island.inset)
                .frame(width: Theme.Island.width)
                .transition(.opacity)
            }
        }
        .frame(width: expanded ? Theme.Island.width : notch.width + wing * 2)
        .background(
            UnevenRoundedRectangle(
                bottomLeadingRadius: expanded ? Theme.Island.radius : 12,
                bottomTrailingRadius: expanded ? Theme.Island.radius : 12, style: .continuous
            )
            .fill(.black)
        )
        .environment(\.colorScheme, .dark)
        .contentShape(Rectangle())
        .onHover(perform: hover)
        .onTapGesture {
            if let agent { model.selectedAgentID = agent.id }
            onOpen()
        }
        .clickable()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(reduceMotion ? nil : Theme.settle, value: expanded)
        .animation(reduceMotion ? nil : Theme.page, value: busy.map(\.id))
        .animation(reduceMotion ? nil : Theme.page, value: finished?.id)
        .onChange(of: busy.map(\.id)) { before, after in
            // Someone just finished: a check in its color for a moment, then back to rest.
            guard let doneID = before.first(where: { !after.contains($0) }), let done = model.agent(doneID) else { return }
            finished = done
            if !model.isWaitingForApproval(doneID) { tell(doneID) }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2.2))
                if finished?.id == doneID { finished = nil }
            }
        }
        .onChange(of: model.agents.filter { model.isWaitingForApproval($0.id) }.map(\.id)) { before, after in
            if let asking = after.first(where: { !before.contains($0) }) { tell(asking) }
        }
        .settles($notice, to: nil, after: Theme.Island.noticeSeconds)
        .environment(\.avatarsStill, true)
        .accessibilityElement(children: expanded ? .contain : .ignore)
        .accessibilityLabel(agent.map { status(of: $0).text } ?? "Muster")
        .accessibilityAddTraits(expanded ? [] : .isButton)
    }

    private func sessionLine(_ agent: Agent) -> some View {
        let line = status(of: agent)
        return HStack(spacing: 8) {
            Text(line.text)
                .font(Theme.islandLine)
                .foregroundStyle(line.tint)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let live = model.liveSession {
                IslandButton(title: live.micState == .muted ? "Unmute" : "Mute", prominent: false) { model.toggleLiveMute() }
                if live.workState.isBusy {
                    IslandButton(title: "Stop", prominent: false) { model.stopLiveTask(reason: "Stopped from island") }
                }
                IslandButton(title: "Close", prominent: false) { model.stopLive(reason: "Closed from island") }
            } else if model.hasActiveDesktopSessions {
                IslandButton(title: "Stop", prominent: false) { model.emergencyStopDesktopSessions(reason: "Stopped from island") }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 38)
    }
}

/// Who needs the person, who is at it and who has answered, a row each. Its own view: it reads the
/// conversations, which change many times a second, and the band above does not.
private struct IslandList: View {
    @Environment(AppModel.self) private var model
    /// The one teammate this is about, when the island opened by itself.
    let only: UUID?
    let onOpen: (CrewUpdate) -> Void

    var body: some View {
        let updates = shown
        VStack(spacing: 2) {
            ForEach(updates.prefix(Theme.Island.rows)) { update in
                // Answered right here, one at a time: the first is the one that has waited its turn.
                let pending = update.state == .waiting && update.id == updates.first?.id ? model.pendingApproval(of: update.agentID) : nil
                VStack(spacing: 0) {
                    IslandRow(update: update, line: pending.map { reason(of: $0.activity) } ?? update.line, lines: only == nil ? 1 : 3, onOpen: { onOpen(update) },
                              onStop: update.state == .working && update.roomID == nil ? { model.stop(update.agentID) } : nil)
                    if let pending {
                        IslandApproval(activity: pending.activity) { model.answerApproval(pending.id, of: update.agentID, approve: $0) }
                    }
                }
            }
            if updates.count > Theme.Island.rows {
                Text("\(updates.count - Theme.Island.rows) more in Muster")
                    .font(Theme.caption).foregroundStyle(.white.opacity(0.45))
                    .padding(.vertical, 4)
            }
        }
    }

    /// Why, beside the name: what exactly is in the box under it, and is not said twice.
    private func reason(of activity: Activity) -> String {
        guard let reason = activity.reason, !reason.isEmpty else { return "Needs your OK" }
        return reason.sentenceStart
    }

    private var shown: [CrewUpdate] {
        guard let only else { return model.crewUpdates }
        return model.crewUpdate(about: only).map { [$0] } ?? []
    }
}

private struct IslandRow: View {
    @Environment(AppModel.self) private var model
    let update: CrewUpdate
    let line: String
    let lines: Int
    let onOpen: () -> Void
    let onStop: (() -> Void)?
    @State private var hovering = false

    var body: some View {
        Button(action: onOpen) {
            HStack(alignment: lines > 1 ? .top : .center, spacing: 10) {
                if let agent = model.agent(update.agentID) {
                    AgentAvatar(agent: agent, size: 26, mood: update.state == .working ? .working : .idle,
                                gaze: update.state == .waiting ? CGPoint(x: 0, y: -0.8) : nil)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(update.title).font(Theme.memberName).foregroundStyle(.white).lineLimit(1)
                    Text(line).font(Theme.smallDetail)
                        .foregroundStyle(update.state == .waiting ? Theme.tint(.amber) : .white.opacity(0.62))
                        .lineLimit(lines)
                        .multilineTextAlignment(.leading)
                        .contentTransition(.opacity)
                }
                Spacer(minLength: 8)
                time.opacity(hovering && onStop != nil ? 0 : 1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(minHeight: Theme.Island.row)
            .background(Color.white.opacity(hovering ? 0.1 : 0), in: RoundedRectangle(cornerRadius: Theme.Island.rowRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        // Over the row, not in it: a button inside a button would open the chat too.
        .overlay(alignment: .trailing) {
            if let onStop, hovering {
                Button(action: onStop) {
                    Image(systemName: "stop.fill").font(Theme.Glyph.meta).foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(.white.opacity(0.18), in: Circle())
                }
                .buttonStyle(PressableStyle())
                .padding(.trailing, 8)
                .help("Stop \(update.title)")
                .accessibilityLabel("Stop \(update.title)")
            }
        }
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .help(line)
    }

    /// Working counts up; the rest says when.
    @ViewBuilder
    private var time: some View {
        if let since = update.since {
            Group {
                if update.state == .working {
                    Text(since, style: .timer)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 44, alignment: .trailing)
                } else {
                    Text(TimeLabels().short(since, now: .now))
                }
            }
            .font(Theme.meta)
            .foregroundStyle(.white.opacity(0.45))
        }
    }
}

/// A way to write to the crew without leaving the app in front, and what runs on its own next.
private struct IslandFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            if let next = model.nextRoutine {
                HStack(spacing: 5) {
                    Image(systemName: "clock").font(Theme.Glyph.meta)
                    Text("\(next.routine.title) · \(TimeLabels().upcoming(next.routine.nextRun, now: .now))").lineLimit(1)
                }
                .font(Theme.smallDetail)
                .foregroundStyle(.white.opacity(0.5))
                .help("\(next.agent.name)’s next routine")
            }
            Spacer(minLength: 8)
            IslandButton(title: "Quick Ask", detail: QuickAskPanel.shortcut == .off ? nil : QuickAskPanel.shortcut.title, prominent: false) {
                NotificationCenter.default.post(name: .musterQuickAsk, object: nil)
            }
        }
        .padding(.leading, 8)
        .padding(.top, 8)
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.1)).frame(height: 1).padding(.horizontal, 8) }
        .padding(.top, 6)
    }
}

/// Three bars that rise and fall like a level meter, in the working teammate's color. Core
/// Animation moves them (`LevelBarsView`): on a SwiftUI timeline, their 20 frames a second redrew
/// the whole window while a room member had the floor, more than a core.
struct ActivityBars: View {
    let tint: Color
    let moving: Bool
    /// Smaller in a room's header than in the island.
    var scale: CGFloat = 1

    var body: some View {
        Group {
            if moving && !LayerMotion.drawnInstead {
                LiveLevelBars(color: tint, scale: scale)
            } else {
                Canvas { canvas, _ in
                    let time = moving ? Date.now.timeIntervalSinceReferenceDate : nil
                    for index in 0..<3 {
                        let rect = LevelBarsView.bar(index, height: LevelBarsView.height(index, at: time), scale: scale)
                        canvas.fill(Path(roundedRect: rect, cornerRadius: rect.width / 2), with: .color(tint))
                    }
                }
            }
        }
        .frame(width: LevelBarsView.size.width * scale, height: LevelBarsView.size.height * scale)
        .accessibilityHidden(true)
    }
}

/// A soft light travelling along the band's lower edge, left to right and back.
private struct WorkingSweep: View {
    let tint: Color
    let moving: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !moving)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let x = moving ? (sin(t * 1.6) + 1) / 2 : 0.5
            GeometryReader { proxy in
                Capsule()
                    .fill(LinearGradient(colors: [tint.opacity(0), tint, tint.opacity(0)], startPoint: .leading, endPoint: .trailing))
                    .frame(width: proxy.size.width * 0.35, height: 1.5)
                    .offset(x: (proxy.size.width * 0.65) * x)
            }
            .frame(height: 1.5)
        }
    }
}

/// A check in a teammate's color: its work just landed.
private struct DoneMark: View {
    let tint: Color

    var body: some View {
        Image(systemName: "checkmark.circle.fill")
            .font(Theme.Glyph.islandDone)
            .foregroundStyle(.white, tint)
    }
}

/// A step waiting on the person, shown under the island: what it wants to do, why, and the two
/// answers. The same answer as the card in the chat.
private struct IslandApproval: View {
    let activity: Activity
    let answer: (Bool) -> Void

    private var summaryText: String {
        activity.desktopConsent?.islandSummary ?? activity.subject
    }

    private var allowTitle: String {
        if let consent = activity.desktopConsent, consent.purpose == .sendCaptureToProvider {
            return "Send"
        }
        if activity.remote != nil { return "Review" }
        if activity.kind == .picture { return "Make" }
        return [.command, .operate, .fillLogin, .fillCard, .fillAddress].contains(activity.kind) ? "Run" : "Allow"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(summaryText)
                .font(activity.kind == .command ? Theme.codeSmall : Theme.smallDetail)
                .foregroundStyle(.white.opacity(0.9))
                // Room for nearly any command: a yes should not go to words nobody could read.
                .lineLimit(8)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
                .help(summaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            HStack(spacing: 8) {
                Spacer(minLength: 4)
                IslandButton(title: "Deny", prominent: false) { answer(false) }
                IslandButton(title: allowTitle, prominent: true) { answer(true) }
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 2)
        .padding(.bottom, 6)
    }
}

private struct IslandButton: View {
    let title: String
    var detail: String?
    let prominent: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).foregroundStyle(prominent ? .black : .white)
                if let detail { Text(detail).foregroundStyle(.white.opacity(0.5)) }
            }
                .font(Theme.memberName)
                .padding(.horizontal, 12)
                .frame(height: 24)
                .background(
                    prominent ? Color.white.opacity(hovering ? 1 : 0.9) : Color.white.opacity(hovering ? 0.22 : 0.12),
                    in: Capsule()
                )
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .clickable()
    }
}
