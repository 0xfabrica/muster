import AppKit
import MusterCore
import SwiftUI

/// Who this chat is with, floating over the middle of it: the conversation scrolls on underneath.
/// A click opens the brains it can run on.
struct ChatHeader: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    let isWorking: Bool
    let toolsBesideTitle: Bool
    @State private var open = false
    @State private var hovering = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 7) {
                AgentAvatar(agent: agent, size: Theme.Header.avatar, mood: isWorking ? .working : .idle)
                Text(agent.name)
                    .font(Theme.Header.title)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(Theme.Glyph.menuChevron)
                    .foregroundStyle(hovering || open ? Theme.secondary : Theme.tertiary)
            }
            .padding(.leading, 8)
            .padding(.trailing, 12)
            .frame(height: Theme.Header.pill)
            // Solid: through glass, the line passing behind read as part of the name.
            .floatingCapsule(fill: hovering || open ? Theme.Conversation.buttonFill : Theme.composer)
            .shadow(color: Theme.Header.shadow, radius: Theme.Header.blur, y: Theme.Header.lift)
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .frame(maxWidth: Theme.Header.widest)
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help("\(agent.name) on \(model.displayModel(for: agent)). Click to change its brain")
        .accessibilityLabel("\(agent.name), \(model.displayModel(for: agent))")
        .accessibilityHint("Shows the brains it can run on")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            ChatIdentityCard(agent: agent, close: { open = false })
        }
        .padding(.horizontal, toolsBesideTitle ? Theme.Header.toolsRoom : Theme.Header.toolInset)
        .frame(maxWidth: .infinity)
        .frame(height: Theme.titleBand)
        .task(id: agent.providerID) { await model.loadModels(for: agent.providerID) }
        .background {
            // Words fade out before they reach the name. The band still moves the window.
            LinearGradient(
                stops: [.init(color: Theme.canvas, location: 0.62), .init(color: Theme.canvas.opacity(0.85), location: 0.8),
                        .init(color: Theme.canvas.opacity(0), location: 1)],
                startPoint: .top, endPoint: .bottom
            )
            .padding(.bottom, -Theme.Header.fade)
            .allowsHitTesting(false)
        }
        .background(WindowDragArea())
    }
}

/// Keep the tools together even when the panel is closed.
struct ChatTools: View {
    let agent: Agent
    @Binding var showsPanel: Bool
    let floating: Bool
    let onEdit: () -> Void
    @State private var showsMemory = false
    @State private var showsRoutines = false

    var body: some View {
        HStack(spacing: Theme.Header.toolSpacing) {
            LiveButton(agentID: agent.id)
            ChromeButton(symbol: "bookmark", help: "What \(agent.name) remembers") { showsMemory = true }
                .sheet(isPresented: $showsMemory) { MemorySheet(agent: agent) }
            ChromeButton(symbol: "clock", help: "\(agent.name)'s routines") { showsRoutines = true }
                .sheet(isPresented: $showsRoutines) { RoutinesSheet(agent: agent) }
            MoreMenu(agent: agent, onEdit: onEdit)
            ChromeButton(
                symbol: floating ? "xmark" : "sidebar.right",
                help: showsPanel ? "Hide \(agent.name)'s panel" : "Show \(agent.name)'s panel",
                isOn: showsPanel && !floating
            ) { showsPanel.toggle() }
        }
        .padding(.horizontal, 2)
        .floatingCapsule()
        .shadow(color: Theme.Header.shadow, radius: Theme.Header.blur, y: Theme.Header.lift)
        .padding(.trailing, Theme.Header.toolInset)
        .frame(height: Theme.titleBand)
    }
}

/// Starts Muster Live with this teammate, or closes it: held in the selected tint while it runs
/// (ADR 0060).
private struct LiveButton: View {
    @Environment(AppModel.self) private var model
    let agentID: UUID
    @State private var showsSetup = false

    var body: some View {
        let isLiveHere = model.liveSession?.agentID == agentID
        ChromeButton(
            symbol: "waveform.badge.mic",
            help: isLiveHere ? "Close Muster Live" : "Start Muster Live, continuous voice control",
            isOn: isLiveHere
        ) {
            if isLiveHere {
                model.stopLive(reason: "Closed from the chat")
            } else {
                showsSetup = true
            }
        }
        .popover(isPresented: $showsSetup, arrowEdge: .bottom) {
            LiveSetupPopoverView(agentID: agentID) { showsSetup = false }
                .environment(model)
        }
    }
}

/// What opens under the name in a chat: the brain it runs on. Where it works is under the message
/// field, with the other things that change mid-task.
public struct ChatIdentityCard: View {
    let agent: Agent
    let query: String
    let close: () -> Void

    public init(agent: Agent, query: String = "", close: @escaping () -> Void) {
        self.agent = agent
        self.query = query
        self.close = close
    }

    public var body: some View {
        BrainShortlist(agent: agent, query: query, close: close)
            .frame(width: Theme.Header.card)
            .popoverSurface()
    }
}

/// Less frequent actions, behind one quiet button.
private struct MoreMenu: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    let onEdit: () -> Void
    @State private var hovering = false

    var body: some View {
        Menu {
            Button("Edit Teammate…", action: onEdit)
            Button("Export Teammate…") { TeammateSharing.export(agent, from: model) }
            Button("Open Workspace in Finder") {
                guard let space = model.localWorkspace(for: agent.id) else { return }
                try? space.prepare()
                NSWorkspace.shared.open(space.root)
            }
            .disabled(!agent.destination.isLocal)
            Divider()
            Button(agent.projectURL == nil ? "Work in a Project…" : "Change Project…") {
                if let folder = ProjectPicker.choose(for: agent) { model.setProject(folder, for: agent.id) }
            }
            if let project = agent.projectURL {
                Button("Stop Working in \(project.lastPathComponent)") { model.setProject(nil, for: agent.id) }
            }
            Divider()
            Button("Copy Conversation as Markdown") { TranscriptSharing.copy(agent, from: model) }
                .disabled(model.messages(for: agent.id).isEmpty)
            Button("Export Conversation…") { TranscriptSharing.export(agent, from: model) }
                .disabled(model.messages(for: agent.id).isEmpty)
            Divider()
            // The teammate reads a summary from here on; the messages stay on screen (ADR 0039).
            Button("Compact Now") { model.compactNow(agent.id) }
                .disabled(model.isStreaming(agent.id) || model.messages(for: agent.id).isEmpty)
            Button("Clear Conversation…") { Removal.conversation(with: agent, in: model).ask() }
                .disabled(model.messages(for: agent.id).isEmpty)
        } label: {
            Image(systemName: "ellipsis")
                .font(Theme.Glyph.menuButton)
                .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                .frame(width: 28, height: 28)
                .background(Theme.hover.shown(when: hovering), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.quiet)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .help("More")
        .accessibilityLabel("More actions for \(agent.name)")
    }
}

struct ModelChip: View {
    let model: String
    let provider: String?

    var body: some View {
        Text(ModelName.display(model))
            .font(Theme.headerMenu)
            .foregroundStyle(Theme.tertiary)
            .help(provider.map { "\(model) via \($0)" } ?? model)
    }
}
