import MusterCore
import SwiftUI

/// Under the message field, lined up with its edges: where the teammate works on the left; how
/// hard it thinks and how freely it acts on the right. The things a person changes mid-task, at
/// hand where they write.
struct ComposerFooter: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    @State private var compact = false

    var body: some View {
        HStack(spacing: 2) {
            if let place = agent.destination.remote {
                RemoteFooter(place: place, compact: compact)
            } else if !agent.destination.isLocal {
                FooterLabel(symbol: "questionmark.folder", title: "Choose where it works", hovering: false, chevron: false)
                    .help("Choose it in this teammate's panel, under Works in. Nothing runs until then")
            } else {
                ProjectMenu(agent: agent) { hovering in
                    FooterLabel(symbol: "folder", title: agent.projectURL?.lastPathComponent ?? (compact ? "Folder" : "Work in a folder"), hovering: hovering)
                        .frame(maxWidth: compact ? Theme.Conversation.shortFolderLimit : Theme.Conversation.folderLimit, alignment: .leading)
                }
            }
            Spacer(minLength: 8)
            if model.provider(agent.providerID)?.takesReasoningEffort == true {
                EffortMenu(compact: compact, agent: agent)
            }
            if agent.destination.isLocal {
                PermissionsMenu(agent: agent)
            } else {
                FooterLabel(symbol: "hand.raised", title: "Asks every step", hovering: false, chevron: false)
                    .help("In a remote workspace nothing runs without your yes, reads included")
            }
            if LocalBrain(providerID: agent.providerID)?.requiresFullAccess == true {
                InfoTip(title: BrainAccessCopy.title, text: BrainAccessCopy.explanation)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .onGeometryChange(for: Bool.self) { $0.size.width < Theme.Conversation.shortFooter } action: { compact = $0 }
    }
}

/// A word and a glyph under the message field: quiet until the pointer is on it.
private struct FooterLabel: View {
    let symbol: String
    let title: String
    var detail: String?
    let hovering: Bool
    var chevron = true

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(Theme.Glyph.footerMenu)
            Text(title).lineLimit(1).truncationMode(.middle)
            if let detail { Text(detail).foregroundStyle(Theme.tertiary) }
            if chevron { Image(systemName: "chevron.down").font(Theme.Glyph.menuChevron) }
        }
        .font(Theme.footerMenu)
        .foregroundStyle(hovering ? Theme.text : Theme.secondary)
        .padding(.horizontal, 7)
        .frame(height: 22)
        .background(Theme.hover.shown(when: hovering), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
    }
}

/// How hard the teammate thinks before it answers, on brains that let the person choose.
private struct EffortMenu: View {
    let compact: Bool
    @Environment(AppModel.self) private var model
    let agent: Agent
    @State private var hovering = false

    var body: some View {
        Menu {
            Section("Reasoning · \(ModelName.display(agent.model))") {
                ForEach(ReasoningEffort.allCases, id: \.self) { effort in
                    Toggle(isOn: Binding(get: { agent.reasoningEffort == effort }, set: { _ in
                        var changed = agent
                        changed.reasoningEffort = effort
                        model.updateAgent(changed)
                    })) {
                        Text(effort.title)
                        Text(Self.detail(effort))
                    }
                }
            }
        } label: {
            FooterLabel(symbol: "brain", title: compact ? agent.reasoningEffort.title : "Thinking", detail: compact ? nil : agent.reasoningEffort.title, hovering: hovering)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help("How hard \(agent.name) thinks before it answers")
    }

    static func detail(_ effort: ReasoningEffort) -> String {
        switch effort {
        case .automatic: "The model decides"
        case .low: "Quick answers"
        case .medium: "Balanced"
        case .high: "Thinks longest, for hard problems"
        }
    }
}

/// Under the message field: how freely this teammate works. Ask first, every read waits for the
/// person; Auto, it reads the web on its own; Full access asks nothing and runs commands with the
/// Mac's own permissions. Holding its work before it passes it on sits here too.
private struct PermissionsMenu: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    @State private var hovering = false
    @State private var confirmingFullAccess = false

    private func set(_ change: (inout Agent) -> Void) {
        var changed = agent
        change(&changed)
        model.updateAgent(changed)
    }

    /// Claude Code is the one brain that only runs with full access (ADR 0034).
    private var locked: Bool { LocalBrain(providerID: agent.providerID)?.requiresFullAccess == true }

    var body: some View {
        Menu {
            Section("Permissions · \(agent.name)") {
                if locked {
                    Toggle(isOn: .constant(true)) {
                        Text("Full access")
                        Text("Required by Claude Code")
                    }
                    .disabled(true)
                } else {
                    Toggle(isOn: Binding(get: { !agent.trustsWeb && !agent.fullAccess }, set: { _ in set { $0.trustsWeb = false; $0.fullAccess = false } })) {
                        Text("Ask first")
                        Text("Every page and command waits for you")
                    }
                    Toggle(isOn: Binding(get: { agent.trustsWeb && !agent.fullAccess }, set: { _ in set { $0.trustsWeb = true; $0.fullAccess = false } })) {
                        Text("Auto")
                        Text("Reads the web on its own; commands ask")
                    }
                    Toggle(isOn: Binding(get: { agent.fullAccess }, set: { on in
                        if on && !agent.fullAccess {
                            confirmingFullAccess = true
                        } else if !on {
                            set { $0.trustsWeb = false; $0.fullAccess = false }
                        }
                    })) {
                        Text("Full access")
                        Text("Runs commands and connectors too, anywhere on this Mac")
                    }
                }
            }
            Section {
                Toggle(isOn: Binding(get: { agent.holdsWork }, set: { on in set { $0.holdsWork = on } })) {
                    Text("Hold work for my OK")
                    Text("Before it passes work to another teammate")
                }
            } footer: {
                Text(locked
                     ? BrainAccessCopy.summary
                     : agent.fullAccess
                         ? "Its commands run anywhere on this Mac and its connectors run without asking. Muster's own sends and posts, and connector tools marked as destructive, still ask."
                         : "Commands, changes and anything that leaves your Mac ask.")
            }
        } label: {
            FooterLabel(
                symbol: locked || agent.fullAccess ? "bolt.shield" : agent.trustsWeb ? "checkmark.shield" : "hand.raised",
                title: locked || agent.fullAccess ? "Full access" : agent.trustsWeb ? "Auto" : "Ask first",
                detail: agent.holdsWork ? "· Holds work" : nil,
                hovering: hovering
            )
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .confirmationDialog("Turn on full access for \(agent.name)?", isPresented: $confirmingFullAccess, titleVisibility: .visible) {
            Button("Turn On Full Access", role: .destructive) {
                set { $0.trustsWeb = true; $0.fullAccess = true }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its commands run with your permissions, anywhere on this Mac, with no approval and no sandbox. Its connectors read and change things without asking. A page it reads can make it act. Muster's own sends and posts, and connector tools marked as destructive, still ask.")
        }
        .onHover { hovering = $0 }
        .clickable()
        .help(locked ? BrainAccessCopy.title : "What \(agent.name) may do without asking")
    }
}
