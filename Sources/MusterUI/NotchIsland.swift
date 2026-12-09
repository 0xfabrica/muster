import AppKit
import MusterCore
import SwiftUI

/// The crew around the camera: a black band that grows out of the notch, Muster's face on the
/// left wing and the teammate that matters most right now on the right. Hovering drops a line
/// with who it is and what it does; a click opens its chat. Only on screens with a notch.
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
        let wing = IslandView.openWing
        let frame = NSRect(
            x: notch.rect.minX - wing,
            // The panel hangs below the notch: its top meets the screen's top edge.
            y: notch.rect.minY - IslandView.drop - IslandView.cardRoom,
            width: notch.rect.width + wing * 2,
            height: notch.rect.height + IslandView.drop + IslandView.cardRoom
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

/// What the island shows. The band is as tall as the notch; the line under it appears on hover
/// in the space the panel keeps for it, so nothing around it moves. Public for `MusterSnapshot`.
public struct IslandView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let notch: CGSize
    let onOpen: () -> Void
    @State private var hovering: Bool

    public init(notch: CGSize, hovering: Bool = false, onOpen: @escaping () -> Void) {
        self.notch = notch
        self.onOpen = onOpen
        _hovering = State(initialValue: hovering)
    }

    /// How far each wing reaches past the notch at rest.
    public static let wing: CGFloat = 38
    /// How far the wings open while the crew works. The panel is this wide all the time; the band
    /// inside grows into it, and the rest is clear.
    public static let openWing: CGFloat = 60
    /// The teammate that just finished, shown as a check for a moment.
    @State private var finished: Agent?
    /// Room under the band for the hover line.
    public static let drop: CGFloat = 34
    /// Clear room under that for a step waiting on the person, answered right here.
    public static let cardRoom: CGFloat = 118

    /// Whoever waits for the person, else whoever works, else whoever has news, else the open chat.
    private var focus: Agent? {
        let agents = model.agents
        return agents.first { model.isWaitingForApproval($0.id) }
            ?? workers.first
            ?? agents.first { model.unreadCount($0.id) > 0 }
            ?? model.agent(model.selectedAgentID ?? UUID())
            ?? agents.first
    }

    private func status(of agent: Agent) -> (text: String, tint: Color) {
        if model.isWaitingForApproval(agent.id) { return ("\(agent.name) is waiting for you", Theme.tint(.amber)) }
        if model.isStreaming(agent.id) { return ("\(agent.name) is working…", Theme.tint(agent.tint)) }
        if let room = model.roomSpeakers.first(where: { $0.value == agent.id }).flatMap({ model.room($0.key) }) {
            return ("\(agent.name) is talking in \(room.name)…", Theme.tint(agent.tint))
        }
        let unread = model.unreadCount(agent.id)
        if unread > 0 { return (unread == 1 ? "\(agent.name) has a new reply" : "\(agent.name) has \(unread) new replies", .white) }
        return ("All quiet", .white.opacity(0.7))
    }

    /// Every teammate at work right now, in the order of the sidebar.
    /// Every teammate at work right now, in a chat or holding the floor in a room, in the order
    /// of the sidebar.
    private var workers: [Agent] {
        let speaking = Set(model.roomSpeakers.values)
        return model.agents.filter { model.isStreaming($0.id) || speaking.contains($0.id) }
    }

    public var body: some View {
        let agent = focus
        let waiting = agent.map { model.isWaitingForApproval($0.id) } ?? false
        let working = agent.map { model.isStreaming($0.id) } ?? false
        let busy = workers
        let tint = busy.first.map { Theme.tint($0.tint) } ?? .white
        let expanded = hovering && agent != nil
        // The wings open while the crew works, to make room for what it is doing.
        let wing = busy.isEmpty && finished == nil ? Self.wing : Self.openWing
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 7) {
                    Image(nsImage: MenuBarIcon.image(attention: false))
                        .renderingMode(.template)
                        .foregroundStyle(.white)
                    if !busy.isEmpty {
                        ActivityBars(tint: tint, moving: !reduceMotion)
                            .transition(.scale(scale: 0.4).combined(with: .opacity))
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
                Group {
                    // Waiting for the person comes first: it is the one thing that needs them.
                    if busy.count > 1 && !waiting {
                        // Who is at it, each with its face and its name in its color.
                        HStack(spacing: 10) {
                            ForEach(busy.prefix(3)) { worker in
                                HStack(spacing: 4) {
                                    AgentAvatar(agent: worker, size: 14, mood: .working)
                                    Text(worker.name)
                                        .font(Theme.authorName)
                                        .foregroundStyle(Theme.tint(worker.tint))
                                }
                            }
                            Text(busy.count > 3 ? "+\(busy.count - 3) working" : "working")
                                .font(Theme.islandLine)
                                .foregroundStyle(.white.opacity(0.55))
                        }
                    } else {
                        let line = status(of: agent)
                        Text(line.text)
                            .font(Theme.islandLine)
                            .foregroundStyle(line.tint)
                    }
                }
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(height: Self.drop - 8)
                .transition(.opacity)

                if waiting, let pending = model.pendingApproval(of: agent.id) {
                    IslandApproval(activity: pending.activity) { approve in
                        model.resolveApproval(pending.id, approve: approve)
                    }
                    .transition(.opacity.combined(with: .offset(y: -4)))
                }
            }
        }
        .background(
            UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12, style: .continuous)
                .fill(.black)
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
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
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2.2))
                if finished?.id == doneID { finished = nil }
            }
        }
        .environment(\.avatarsStill, true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(agent.map { status(of: $0).text } ?? "Muster")
        .accessibilityAddTraits(.isButton)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(activity.subject)
                .font(activity.kind == .command ? Theme.codeSmall : Theme.smallDetail)
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(2)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            HStack(spacing: 8) {
                if let reason = activity.reason, !reason.isEmpty {
                    Text(reason)
                        .font(Theme.caption)
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                IslandButton(title: "Deny", prominent: false) { answer(false) }
                IslandButton(title: activity.kind == .command ? "Run" : "Allow", prominent: true) { answer(true) }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }
}

private struct IslandButton: View {
    let title: String
    let prominent: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.memberName)
                .foregroundStyle(prominent ? .black : .white)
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
