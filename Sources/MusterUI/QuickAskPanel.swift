import AppKit
import Carbon.HIToolbox
import MusterCore
import SwiftUI

/// Configurable global hotkey that opens Quick Ask from any app on this Mac.
public enum QuickAskShortcut: String, CaseIterable, Identifiable, Sendable {
    case optionSpace
    case controlSpace
    case commandShiftSpace
    case off

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .optionSpace: "⌥Space"
        case .controlSpace: "⌃Space"
        case .commandShiftSpace: "⇧⌘Space"
        case .off: "Off"
        }
    }

    var carbonModifiers: UInt32 {
        switch self {
        case .optionSpace: UInt32(optionKey)
        case .controlSpace: UInt32(controlKey)
        case .commandShiftSpace: UInt32(cmdKey | shiftKey)
        case .off: 0
        }
    }
}

/// Destination a Quick Ask message can be routed to: a teammate or a room.
public enum QuickAskTarget: Equatable, Identifiable, Sendable {
    case agent(Agent)
    case room(Room)

    public var id: UUID {
        switch self {
        case let .agent(a): a.id
        case let .room(r): r.id
        }
    }

    public var name: String {
        switch self {
        case let .agent(a): a.name
        case let .room(r): r.name
        }
    }
}

/// Floating Quick Ask panel invocable from any Mac app via a global shortcut (⌥Space by default).
/// Lets the person fire off a quick request to any teammate or room without bringing the main
/// Muster window forward, or press ⌘↵ to send and open Muster on that conversation.
@MainActor
public final class QuickAskPanel: NSObject, NSWindowDelegate {
    public static let shortcutKey = "quickAskShortcut"
    public static let lastTargetKey = "quickAskLastTargetID"

    public static var shortcut: QuickAskShortcut {
        get {
            guard let raw = UserDefaults.standard.string(forKey: shortcutKey),
                  let parsed = QuickAskShortcut(rawValue: raw)
            else { return .optionSpace }
            return parsed
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: shortcutKey)
        }
    }

    private let model: AppModel
    private let onOpenMainWindow: () -> Void
    private var panel: KeyableFloatingPanel?
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var defaultsObserver: NSObjectProtocol?
    private var registeredShortcut: QuickAskShortcut = .off

    private static weak var activeInstance: QuickAskPanel?

    public init(model: AppModel, onOpenMainWindow: @escaping () -> Void) {
        self.model = model
        self.onOpenMainWindow = onOpenMainWindow
        super.init()
        Self.activeInstance = self
        installHotKeyHandler()
        applySavedShortcut()
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.applySavedShortcut()
            }
        }
    }

    public func teardown() {
        unregisterHotKey()
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
        if let defaultsObserver {
            NotificationCenter.default.removeObserver(defaultsObserver)
            self.defaultsObserver = nil
        }
        panel?.orderOut(nil)
        panel = nil
    }

    public func toggle() {
        if let panel, panel.isVisible {
            hide()
        } else {
            show()
        }
    }

    public func show() {
        let panel = panel ?? makePanel()
        let root = QuickAskView(
            onDismiss: { [weak self] in self?.hide() },
            onOpenMainWindow: { [weak self] target in
                switch target {
                case let .agent(agent): self?.model.selectedAgentID = agent.id
                case let .room(room): self?.model.selectedRoomID = room.id
                }
                self?.hide()
                self?.onOpenMainWindow()
                NSApp.activate()
            }
        )
        .environment(model)

        let host = NSHostingView(rootView: root)
        panel.contentView = host
        let fitting = host.fittingSize
        let width: CGFloat = 560
        let height = max(148, min(fitting.height, 300))

        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            let x = frame.midX - width / 2
            let y = frame.maxY - height - max(72, frame.height * 0.16)
            panel.setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: width, height: height), display: true)
        } else {
            panel.setContentSize(NSSize(width: width, height: height))
            panel.center()
        }
        // Keep the main Muster window behind whatever app the person is in: a non-activating panel
        // accepts typing once made key without pulling the rest of the app forward.
        panel.orderFrontRegardless()
        panel.makeKey()
        self.panel = panel
    }

    public func hide() {
        panel?.orderOut(nil)
    }

    public func windowDidResignKey(_ notification: Notification) {
        hide()
    }

    private func makePanel() -> KeyableFloatingPanel {
        let panel = KeyableFloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 168),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.delegate = self
        return panel
    }

    private func installHotKeyHandler() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let callback: EventHandlerUPP = { _, event, _ in
            var hotKeyID = EventHotKeyID()
            GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            if hotKeyID.signature == 0x4D535452 && hotKeyID.id == 1 {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        QuickAskPanel.activeInstance?.toggle()
                    }
                }
            }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &eventType, nil, &handlerRef)
    }

    private func applySavedShortcut() {
        let desired = Self.shortcut
        guard desired != registeredShortcut else { return }
        unregisterHotKey()
        registeredShortcut = desired
        guard desired != .off else { return }
        let hotKeyID = EventHotKeyID(signature: 0x4D535452, id: 1) // "MSTR"
        RegisterEventHotKey(
            UInt32(kVK_Space),
            desired.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
    }

    private func unregisterHotKey() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
    }
}

/// Borderless NSPanel that accepts keyboard input without activating the whole app.
private final class KeyableFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Content of the floating Quick Ask panel. Public so `MusterSnapshot --quick-ask` can render it.
public struct QuickAskView: View {
    @Environment(AppModel.self) private var model
    public var autofocus: Bool
    public var onDismiss: () -> Void
    public var onOpenMainWindow: (QuickAskTarget) -> Void

    @State private var selectedTargetID: UUID?
    @State private var text = ""
    @State private var pasteboardSnippet: String?
    @FocusState private var fieldFocused: Bool

    public init(
        initialText: String = "",
        autofocus: Bool = true,
        onDismiss: @escaping () -> Void = {},
        onOpenMainWindow: @escaping (QuickAskTarget) -> Void = { _ in }
    ) {
        self._text = State(initialValue: initialText)
        self.autofocus = autofocus
        self.onDismiss = onDismiss
        self.onOpenMainWindow = onOpenMainWindow
    }

    private var visibleAgents: [Agent] {
        model.agents.filter { !$0.isHidden }
    }

    private var allTargets: [QuickAskTarget] {
        visibleAgents.map(QuickAskTarget.agent) + model.roomList.map(QuickAskTarget.room)
    }

    /// Leading `@Name ` routes directly to that teammate or room without clicking.
    private var mentionTarget: (target: QuickAskTarget, remainder: String)? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("@") else { return nil }
        let afterAt = trimmed.dropFirst()
        for target in allTargets {
            if afterAt.lowercased().hasPrefix(target.name.lowercased()) {
                let end = afterAt.index(afterAt.startIndex, offsetBy: target.name.count)
                if end == afterAt.endIndex || afterAt[end].isWhitespace {
                    let rest = String(afterAt[end...]).trimmingCharacters(in: .whitespaces)
                    return (target, rest)
                }
            }
        }
        return nil
    }

    private var activeTarget: QuickAskTarget? {
        if let mentioned = mentionTarget?.target { return mentioned }
        if let id = selectedTargetID, let found = allTargets.first(where: { $0.id == id }) { return found }
        if let savedRaw = UserDefaults.standard.string(forKey: QuickAskPanel.lastTargetKey),
           let savedID = UUID(uuidString: savedRaw),
           let saved = allTargets.first(where: { $0.id == savedID }) {
            return saved
        }
        return allTargets.first
    }

    private var trimmedPayload: String {
        if let mention = mentionTarget { return mention.remainder }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSend: Bool {
        activeTarget != nil && !trimmedPayload.isEmpty
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            targetStrip
            inputBar
            footerBar
        }
        .background { keyboardShortcuts }
        // 14 pt inner input radius + 12 pt outer padding ≈ concentric 22 pt shell.
        .padding(12)
        .frame(width: 560)
        .background(Theme.composer, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Theme.hairlineStrong, lineWidth: 1)
        )
        .onAppear {
            if autofocus { fieldFocused = true }
            if let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !clip.isEmpty, clip.count <= 2_000, clip != text {
                pasteboardSnippet = clip
            }
        }
    }

    private var targetStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(visibleAgents) { agent in
                    QuickAskAgentChip(
                        agent: agent,
                        isSelected: activeTarget?.id == agent.id,
                        isWorking: model.isStreaming(agent.id)
                    ) {
                        select(agent.id)
                    }
                }
                if !model.roomList.isEmpty {
                    Rectangle()
                        .fill(Theme.hairlineStrong)
                        .frame(width: 1, height: 16)
                        .padding(.horizontal, 2)
                    ForEach(model.roomList) { room in
                        QuickAskRoomChip(
                            room: room,
                            members: room.memberIDs.compactMap { model.agent($0) },
                            isSelected: activeTarget?.id == room.id
                        ) {
                            select(room.id)
                        }
                    }
                }
            }
            // Room for the selected chip's ring, which the scroll view would otherwise clip.
            .padding(1)
        }
        // More chips than fit fade out at the edge instead of being cut by it.
        .mask(
            LinearGradient(
                stops: [.init(color: .black, location: 0.92), .init(color: .clear, location: 1)],
                startPoint: .leading, endPoint: .trailing
            )
        )
    }

    private var inputBar: some View {
        HStack(alignment: .center, spacing: 10) {
            TextField(
                activeTarget.map { "Ask \($0.name)… (or type @Name)" } ?? "Ask your crew…",
                text: $text,
                axis: .vertical
            )
            .textFieldStyle(.plain)
            .font(Theme.body)
            .foregroundStyle(Theme.text)
            .lineLimit(1...5)
            .focused($fieldFocused)
            .onSubmit { submit(openWindow: false) }

            Button {
                submit(openWindow: false)
            } label: {
                Image(systemName: "arrow.up")
                    .font(Theme.Glyph.send)
                    .foregroundStyle(canSend ? Theme.userText : Theme.tertiary)
                    .frame(width: 28, height: 28)
                    .background(
                        canSend ? Theme.userBubble : Theme.raised,
                        in: Circle()
                    )
            }
            .buttonStyle(PressableStyle())
            .disabled(!canSend)
            .clickable()
            .help("Send (↵)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(fieldFocused ? Theme.focusRing : Theme.hairlineStrong, lineWidth: 1)
        )
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            if let snippet = pasteboardSnippet {
                Button {
                    if text.isEmpty { text = snippet } else { text += "\n" + snippet }
                    pasteboardSnippet = nil
                } label: {
                    Label("Paste clipboard", systemImage: "doc.on.clipboard")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Theme.raised, in: Capsule())
                }
                .buttonStyle(PressableStyle())
                .clickable()
                .help(snippet.count > 120 ? String(snippet.prefix(120)) + "…" : snippet)
            }

            Spacer(minLength: 8)

            HStack(spacing: 10) {
                hint("↵", "Send")
                Button { submit(openWindow: true) } label: {
                    hint("⌘↵", "Send & open")
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canSend)
                .clickable()
                Button(action: onDismiss) {
                    hint("Esc", "Close")
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .clickable()
            }
        }
    }

    private var keyboardShortcuts: some View {
        let targets = allTargets
        let count = min(9, targets.count)
        return Group {
            Button("") { cycleTarget(-1) }.keyboardShortcut(.leftArrow, modifiers: .option)
            Button("") { cycleTarget(1) }.keyboardShortcut(.rightArrow, modifiers: .option)
            ForEach(0..<count, id: \.self) { index in
                Button("") { select(targets[index].id) }
                    .keyboardShortcut(KeyEquivalent(Swift.Character("\(index + 1)")), modifiers: .command)
            }
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private func select(_ id: UUID) {
        selectedTargetID = id
        UserDefaults.standard.set(id.uuidString, forKey: QuickAskPanel.lastTargetKey)
    }

    private func cycleTarget(_ delta: Int) {
        let targets = allTargets
        guard !targets.isEmpty else { return }
        let current = activeTarget.flatMap { active in targets.firstIndex(where: { $0.id == active.id }) } ?? 0
        let next = (current + delta + targets.count) % targets.count
        select(targets[next].id)
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(key)
                .font(Theme.meta)
                .foregroundStyle(Theme.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            Text(label)
                .font(Theme.caption)
                .foregroundStyle(Theme.tertiary)
        }
    }

    private func submit(openWindow: Bool) {
        guard let target = activeTarget, !trimmedPayload.isEmpty else { return }
        select(target.id)
        switch target {
        case let .agent(agent):
            model.send(trimmedPayload, to: agent.id)
        case let .room(room):
            model.post(trimmedPayload, to: room.id)
        }
        text = ""
        if openWindow {
            onOpenMainWindow(target)
        } else {
            onDismiss()
        }
    }
}

private struct QuickAskAgentChip: View {
    let agent: Agent
    let isSelected: Bool
    let isWorking: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                AgentAvatar(agent: agent, size: 20, mood: isWorking ? .working : .idle)
                Text(agent.name)
                    .font(Theme.rowDetail.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Theme.text : Theme.secondary)
                    .lineLimit(1)
            }
            .padding(.leading, 5)
            .padding(.trailing, 9)
            .frame(height: 28)
            .background(
                isSelected ? Theme.selected : hovering ? Theme.hover : Theme.raised.opacity(0.6),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(isSelected ? Theme.hairlineStrong : .clear, lineWidth: 1)
            )
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
    }
}

private struct QuickAskRoomChip: View {
    let room: Room
    let members: [Agent]
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                RoomAvatar(members: members, size: 20)
                Text(room.name)
                    .font(Theme.rowDetail.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Theme.text : Theme.secondary)
                    .lineLimit(1)
            }
            .padding(.leading, 5)
            .padding(.trailing, 9)
            .frame(height: 28)
            .background(
                isSelected ? Theme.selected : hovering ? Theme.hover : Theme.raised.opacity(0.6),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(isSelected ? Theme.hairlineStrong : .clear, lineWidth: 1)
            )
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
    }
}
