import AppKit
import MusterCore
import SwiftUI

/// The crew from the menu bar: who is working, who waits for the person, what is new.
/// Clicking a teammate opens its chat in the main window.
public struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    let onOpen: () -> Void

    public init(onOpen: @escaping () -> Void) {
        self.onOpen = onOpen
    }

    /// Whoever needs the person first, then whoever is busy, then the rest in sidebar order.
    private var crew: [Agent] {
        let attentionIDs = Set(model.attentionItems.map(\.agentID))
        return model.agents.enumerated().sorted { a, b in
            let left = rank(a.element, attentionIDs: attentionIDs), right = rank(b.element, attentionIDs: attentionIDs)
            return left == right ? a.offset < b.offset : left < right
        }.map(\.element)
    }

    private func rank(_ agent: Agent, attentionIDs: Set<UUID>) -> Int {
        if attentionIDs.contains(agent.id) || model.isWaitingForApproval(agent.id) { return 0 }
        if model.isStreaming(agent.id) { return 1 }
        if model.unreadCount(agent.id) > 0 { return 2 }
        return 3
    }

    public var body: some View {
        let waitingCount = model.attentionItems.count
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Muster")
                    .font(Theme.title)
                    .foregroundStyle(Theme.text)
                Spacer()
                if model.workingCount > 0 {
                    Button("Stop all") { model.stopAllWorking() }
                        .buttonStyle(.pill)
                        .help("Stop every working teammate and room (⌥⌘.)")
                } else {
                    HStack(spacing: 5) {
                        if waitingCount > 0 {
                            Circle()
                                .fill(Theme.tint(.amber))
                                .frame(width: 6, height: 6)
                        }
                        Text(summary)
                            .font(Theme.meta)
                            .foregroundStyle(waitingCount > 0 ? Theme.tint(.amber) : Theme.tertiary)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)

            ScrollView {
                VStack(spacing: 2) {
                    ForEach(crew) { agent in
                        MenuBarRow(agent: agent) {
                            model.selectedAgentID = agent.id
                            onOpen()
                        }
                    }
                }
                .padding(.horizontal, 6)
            }
            .frame(maxHeight: 360)
            .fixedSize(horizontal: false, vertical: true)

            Rectangle().fill(Theme.hairline).frame(height: 1).padding(.top, 6)
            VStack(spacing: 2) {
                MenuBarAction(title: "Open Muster", shortcut: "⌘0", action: onOpen)
                MenuBarAction(title: "Quick Ask…", shortcut: QuickAskPanel.shortcut == .off ? "" : QuickAskPanel.shortcut.title) {
                    NotificationCenter.default.post(name: .musterQuickAsk, object: nil)
                }
                MenuBarAction(title: "Quick Open…", shortcut: "⌘K") {
                    onOpen()
                    NotificationCenter.default.post(name: .musterCommandPalette, object: nil)
                }
                MenuBarAction(title: "Settings…", shortcut: "⌘,") {
                    NSApp.activate()
                    openSettings()
                }
                MenuBarAction(title: "Quit Muster", shortcut: "⌘Q") { NSApp.terminate(nil) }
            }
            .padding(6)
        }
        .frame(width: 300)
        .background(Theme.canvas)
        .environment(\.avatarsStill, true)
    }

    private var summary: String {
        let waiting = model.attentionItems.count
        let working = model.agents.filter { model.isStreaming($0.id) }.count
        if waiting > 0 { return waiting == 1 ? "1 waits for you" : "\(waiting) wait for you" }
        if working > 0 { return "\(working) working" }
        return "All quiet"
    }
}

private struct MenuBarRow: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    let action: () -> Void
    @State private var hovering = false

    private var attention: AttentionItem? {
        model.attentionItems.first { $0.agentID == agent.id }
    }
    private var waiting: Bool { attention != nil || model.isWaitingForApproval(agent.id) }
    private var working: Bool { model.isStreaming(agent.id) }
    private var unread: Int { model.unreadCount(agent.id) }

    /// The live approval or held handoff card waiting right now, for 1-click triage from the menu bar.
    private var pendingCard: AppModel.PendingApproval? {
        model.pendingApproval(in: agent.id)
    }

    private var detail: String {
        if let card = pendingCard { return card.subject }
        if let attention { return attention.detail }
        if waiting { return "Waiting for you" }
        if working { return "Working…" }
        if let last = model.messages(for: agent.id).last, !last.isError { return last.preview }
        return agent.role
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: action) {
                HStack(spacing: 10) {
                    AgentAvatar(agent: agent, size: 28, mood: working ? .working : .idle)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text(agent.name)
                                .font(Theme.rowTitle)
                                .foregroundStyle(Theme.text)
                                .lineLimit(1)
                            if let attention {
                                Text(attention.kind.label)
                                    .font(Theme.tag)
                                    .foregroundStyle(Theme.tint(.amber))
                                    .lineLimit(1)
                            }
                        }
                        Text(detail)
                            .font(Theme.rowDetail)
                            .foregroundStyle(waiting ? Theme.tint(.amber) : working ? Theme.tint(agent.tint) : Theme.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    if waiting {
                        Circle()
                            .fill(Theme.tint(.amber))
                            .frame(width: 7, height: 7)
                    } else {
                        // Always laid out, so a reply arriving never shifts the name.
                        UnreadBadge(count: max(unread, 1))
                            .opacity(unread > 0 && !working ? 1 : 0)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(hovering ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .onHover { hovering = $0 }
            .animation(Theme.quick, value: hovering)
            .gazeBlock()

            if let card = pendingCard {
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    Button(card.denyLabel) {
                        model.resolveApproval(card.messageID, approve: false)
                    }
                    .buttonStyle(.pill)
                    Button(card.approveLabel) {
                        model.resolveApproval(card.messageID, approve: true)
                    }
                    .buttonStyle(MenuBarApprovePillStyle())
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 6)
            }
        }
    }
}

private struct MenuBarApprovePillStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.chip)
            .foregroundStyle(Theme.userText)
            .padding(.horizontal, 10)
            .frame(height: 22)
            .background(Theme.userBubble, in: Capsule())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(Theme.quick, value: configuration.isPressed)
            .clickable()
    }
}

private struct MenuBarAction: View {
    let title: String
    let shortcut: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            // Like a menu item: the accent color under the pointer, at once, with white words.
            HStack {
                Text(title)
                    .font(Theme.rowTitle)
                    .foregroundStyle(hovering ? .white : Theme.text)
                Spacer()
                Text(shortcut)
                    .font(Theme.meta)
                    .foregroundStyle(hovering ? .white.opacity(0.8) : Theme.tertiary)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(hovering ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .clickable()
    }
}

/// The menu bar mark: a round face with the crew's two pill eyes cut out, drawn as a template
/// so macOS tints it. A small dot joins it while a teammate waits for the person.
public enum MenuBarIcon {
    public static let key = "showsMenuBarIcon"

    /// On unless the person switched it off in Settings.
    public static var isShown: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    public static func image(attention: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            let face = NSBezierPath(ovalIn: NSRect(x: 1.5, y: 1.5, width: 15, height: 15))
            for x in [6.0, 10.0] {
                face.append(NSBezierPath(roundedRect: NSRect(x: x, y: 6.5, width: 2, height: 5), xRadius: 1, yRadius: 1))
            }
            face.windingRule = .evenOdd
            NSColor.black.setFill()
            face.fill()
            if attention {
                // Cut a ring so the dot reads apart from the face, then fill the dot.
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: NSRect(x: 11, y: 11, width: 7.5, height: 7.5)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                NSBezierPath(ovalIn: NSRect(x: 12.25, y: 12.25, width: 5, height: 5)).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = attention ? "Muster, a teammate is waiting for you" : "Muster"
        return image
    }
}
