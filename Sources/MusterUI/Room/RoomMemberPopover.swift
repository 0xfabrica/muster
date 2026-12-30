import AppKit
import MusterCore
import SwiftUI

/// Quick controls for one teammate inside a room: switch provider, model, or reasoning effort
/// right from the room, see the uncached re-read cost, jump to its chat, or open the full editor.
struct RoomMemberPopover: View {
    @Environment(AppModel.self) private var model

    let agentID: UUID
    let roomID: UUID
    let onEdit: (Agent) -> Void
    let close: () -> Void

    @State private var originalProviderID: UUID?
    @State private var originalModel: String?
    @State private var refreshing = false

    private var agent: Agent? { model.agent(agentID) }

    var body: some View {
        if let agent {
            let impact = model.brainSwitchImpact(for: agent.id, in: roomID)
            let switched = hasSwitchedBrain(for: agent)
            let provider = model.provider(agent.providerID)

            VStack(alignment: .leading, spacing: 12) {
                MemberPopoverHeader(agent: agent)

                Rectangle().fill(Theme.hairline).frame(height: 1)

                MemberBrainControls(
                    agent: agent,
                    current: provider,
                    refreshing: refreshing,
                    onSelectProvider: { switchProvider(of: agent, to: $0) },
                    onSelectModel: { switchModel(of: agent, to: $0) },
                    onSelectReasoning: { switchReasoning(of: agent, to: $0) },
                    onRefreshModels: { refreshModels(for: agent.providerID) },
                    onManageBrains: openBrainSettings,
                    onEditTeammate: { editTeammate(agent) }
                )

                if impact.isSignificant {
                    BrainSwitchNotice(
                        impact: impact,
                        emphasized: switched,
                        onCompact: impact.canCompact ? { compactRoom() } : nil
                    )
                }

                Rectangle().fill(Theme.hairline).frame(height: 1)

                MemberPopoverFooter(
                    onOpenChat: { openChat(for: agent) },
                    onEditTeammate: { editTeammate(agent) }
                )
            }
            .padding(14)
            .frame(width: 332, alignment: .leading)
            // Keep the popover's single preview avatar still so hovering/clicking never starts a live layer loop.
            .environment(\.avatarsStill, true)
            .onAppear { captureInitialBrain(from: agent) }
            .task(id: agent.providerID) {
                await model.loadModels(for: agent.providerID)
                // If the user switched to Codex while its catalog was still empty, pin the exact
                // default model as soon as ~/.codex/config.toml or models_cache.json loads.
                if let latest = model.agent(agentID),
                   latest.providerID == LocalBrain.codex.providerID,
                   latest.model.isEmpty {
                    let resolved = model.preferredModel(for: latest.providerID)
                    if !resolved.isEmpty {
                        var updated = latest
                        updated.model = resolved
                        model.updateAgent(updated)
                    }
                }
            }
        }
    }
}

// MARK: - Actions & State Helpers

private extension RoomMemberPopover {
    func captureInitialBrain(from agent: Agent) {
        guard originalProviderID == nil else { return }
        originalProviderID = agent.providerID
        originalModel = agent.model
    }

    func hasSwitchedBrain(for agent: Agent) -> Bool {
        (originalProviderID != nil && originalProviderID != agent.providerID)
            || (originalModel != nil && originalModel != agent.model)
    }

    func switchProvider(of agent: Agent, to provider: ProviderConfig) {
        guard agent.providerID != provider.id else { return }
        model.selectBrain(for: agent.id, providerID: provider.id, model: model.preferredModel(for: provider.id))
    }

    func switchModel(of agent: Agent, to name: String) {
        guard agent.model != name else { return }
        model.selectBrain(for: agent.id, providerID: agent.providerID, model: name)
    }

    func switchReasoning(of agent: Agent, to effort: ReasoningEffort) {
        guard agent.reasoningEffort != effort else { return }
        var changed = agent
        changed.reasoningEffort = effort
        model.updateAgent(changed)
    }

    func refreshModels(for providerID: UUID) {
        guard !refreshing else { return }
        refreshing = true
        Task {
            await model.loadModels(for: providerID, refresh: true)
            refreshing = false
        }
    }

    func compactRoom() {
        model.compactRoom(roomID)
    }

    func openChat(for agent: Agent) {
        close()
        model.selectedAgentID = agent.id
    }

    func editTeammate(_ agent: Agent) {
        // Close the popover before presenting the sheet on the main window so macOS does not
        // dismiss the sheet alongside the closing popover.
        close()
        DispatchQueue.main.async {
            onEdit(agent)
        }
    }

    func openBrainSettings() {
        close()
        NotificationCenter.default.post(
            name: .musterShowSettings,
            object: nil,
            userInfo: ["tab": SettingsView.Tab.brains.rawValue]
        )
    }
}

// MARK: - Subviews

private struct MemberPopoverHeader: View {
    let agent: Agent

    var body: some View {
        HStack(spacing: 10) {
            AgentAvatar(agent: agent, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(agent.name)
                        .font(Theme.title)
                        .foregroundStyle(Theme.tint(agent.tint))
                        .lineLimit(1)
                    if agent.fullAccess {
                        Text("Full access")
                            .font(Theme.tag)
                            .foregroundStyle(Theme.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Theme.raised, in: Capsule())
                    }
                }
                Text(agent.role.isEmpty ? "No role set" : agent.role)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
    }
}

/// Inline Provider, Model, and Reasoning pickers plus local-brain / missing-key notes.
private struct MemberBrainControls: View {
    @Environment(AppModel.self) private var model

    let agent: Agent
    let current: ProviderConfig?
    let refreshing: Bool
    let onSelectProvider: (ProviderConfig) -> Void
    let onSelectModel: (String) -> Void
    let onSelectReasoning: (ReasoningEffort) -> Void
    let onRefreshModels: () -> Void
    let onManageBrains: () -> Void
    let onEditTeammate: () -> Void

    private var readyProviders: [ProviderConfig] {
        model.providers.filter { isReady($0) || $0.id == agent.providerID }
    }

    private var waitingProviders: [ProviderConfig] {
        model.providers.filter { !isReady($0) && $0.id != agent.providerID }
    }

    private var choices: [String] {
        var names = model.frontierModelChoices(for: agent.providerID, including: agent.model)
        if let brain = LocalBrain(providerID: agent.providerID),
           brain == .codex || brain == .gemini, names.isEmpty {
            names = [""]
        }
        return names
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("BRAIN")
                .font(Theme.menuSection)
                .foregroundStyle(Theme.tertiary)

            PopoverMenuRow(title: "Provider") {
                Menu {
                    ForEach(readyProviders) { provider in
                        Toggle(isOn: Binding(
                            get: { provider.id == agent.providerID },
                            set: { _ in onSelectProvider(provider) }
                        )) {
                            ProviderMenuLabel(provider: provider)
                        }
                    }
                    if !waitingProviders.isEmpty {
                        Divider()
                        Menu("Needs a key or sign-in") {
                            ForEach(waitingProviders) { provider in
                                Toggle(isOn: Binding(
                                    get: { provider.id == agent.providerID },
                                    set: { _ in onSelectProvider(provider) }
                                )) {
                                    ProviderMenuLabel(provider: provider)
                                }
                            }
                        }
                    }
                    Divider()
                    Button("Manage Brains…", action: onManageBrains)
                } label: {
                    HStack(spacing: 5) {
                        if let brand = current?.brand, let mark = BrandImages.menuImage(for: brand, side: 12) {
                            Image(nsImage: mark)
                                .renderingMode(mark.isTemplate ? .template : .original)
                        }
                        Text(current?.name ?? "None")
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(Theme.Glyph.chevron)
                            .foregroundStyle(Theme.tertiary)
                    }
                }
                .menuStyle(.button)
                .buttonStyle(.quiet)
                .menuIndicator(.hidden)
                .clickable()
            }

            HStack(spacing: 6) {
                Text("Model")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                Spacer(minLength: 8)
                if let current, canRefresh(current) {
                    Button(action: onRefreshModels) {
                        Group {
                            if refreshing {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(Theme.Glyph.smallButton)
                                    .foregroundStyle(Theme.tertiary)
                            }
                        }
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .disabled(refreshing)
                    .clickable(!refreshing)
                    .help("Refresh detected models")
                }
                PopoverControlPill {
                    Menu {
                        if let current {
                            Section(sectionTitle(for: current)) {
                                ForEach(choices, id: \.self) { name in
                                    let missing = unavailable(name, in: current)
                                    let label = displayName(for: name, in: current)
                                    Toggle(isOn: Binding(
                                        get: { name == agent.model },
                                        set: { _ in onSelectModel(name) }
                                    )) {
                                        Text(label)
                                        if missing {
                                            Text(current.id == ChatGPTPlan.providerID
                                                ? "Not on your ChatGPT plan"
                                                : "Not available with this sign-in")
                                        }
                                    }
                                    .disabled(missing)
                                }
                            }
                            Divider()
                            Button("All Models & Custom…", action: onEditTeammate)
                            Button("Refresh Models", action: onRefreshModels)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(model.displayModel(for: agent))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(Theme.Glyph.chevron)
                                .foregroundStyle(Theme.tertiary)
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(.quiet)
                    .menuIndicator(.hidden)
                    .clickable()
                }
            }

            if current?.takesReasoningEffort == true {
                PopoverMenuRow(title: "Reasoning") {
                    Menu {
                        ForEach(ReasoningEffort.allCases, id: \.self) { effort in
                            Toggle(isOn: Binding(
                                get: { agent.reasoningEffort == effort },
                                set: { _ in onSelectReasoning(effort) }
                            )) {
                                Text(effort.title)
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(agent.reasoningEffort.title)
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(Theme.Glyph.chevron)
                                .foregroundStyle(Theme.tertiary)
                        }
                    }
                    .menuStyle(.button)
                    .buttonStyle(.quiet)
                    .menuIndicator(.hidden)
                    .clickable()
                }
            }

            if let brain = LocalBrain(providerID: agent.providerID), brain.personalUseOnly {
                BrainAccessNote(brain: brain)
            }

            if model.needsKey(agent) {
                MemberMissingKeyBanner(providerName: current?.name, onOpenSettings: onManageBrains)
            }
        }
    }
}

private extension MemberBrainControls {
    func isReady(_ provider: ProviderConfig) -> Bool {
        if provider.requiresKey { return !model.apiKey(for: provider.id).isEmpty }
        if provider.id == ChatGPTPlan.providerID { return model.isChatGPTSignedIn }
        return true
    }

    func canRefresh(_ provider: ProviderConfig) -> Bool {
        if provider.id == ChatGPTPlan.providerID { return model.isChatGPTSignedIn }
        if provider.requiresKey { return !model.apiKey(for: provider.id).isEmpty }
        return true
    }

    func unavailable(_ name: String, in provider: ProviderConfig) -> Bool {
        if LocalBrain(providerID: provider.id) != nil { return false }
        if provider.id == ChatGPTPlan.providerID, name == ChatGPTPlan.latestModel { return false }
        let offered: Set<String>?
        if provider.id == ChatGPTPlan.providerID {
            offered = model.chatGPTAvailableModelIDs
        } else if let list = model.offeredModels[provider.id], !list.isEmpty {
            offered = Set(list)
        } else {
            offered = nil
        }
        guard let offered else { return false }
        return !offered.contains(name)
    }

    func displayName(for name: String, in provider: ProviderConfig?) -> String {
        guard let provider else { return ModelName.display(name) }
        return model.displayModel(for: name, providerID: provider.id)
    }

    func sectionTitle(for provider: ProviderConfig) -> String {
        if provider.id == ChatGPTPlan.providerID {
            if !isReady(provider) { return "\(provider.name) · not signed in" }
            if let tier = model.chatGPTLink?.planTier { return "\(provider.name) · \(tier.title)" }
            return provider.name
        }
        return isReady(provider) ? provider.name : "\(provider.name) · no key yet"
    }
}

private struct ProviderMenuLabel: View {
    let provider: ProviderConfig

    var body: some View {
        if let mark = provider.brand.flatMap({ BrandImages.menuImage(for: $0) }) {
            Label { Text(provider.name) } icon: { Image(nsImage: mark) }
        } else {
            Text(provider.name)
        }
    }
}

private struct MemberMissingKeyBanner: View {
    let providerName: String?
    let onOpenSettings: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "key")
                .font(Theme.Glyph.smallButton)
                .foregroundStyle(Theme.tint(.amber))
            Text("\(providerName ?? "This provider") needs a key or sign-in.")
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.secondary)
            Spacer(minLength: 4)
            Button("Settings", action: onOpenSettings)
                .buttonStyle(TextLinkStyle(color: Theme.text))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Theme.tint(.amber).opacity(0.09), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.tint(.amber).opacity(0.28), lineWidth: 1))
    }
}

private struct MemberPopoverFooter: View {
    let onOpenChat: () -> Void
    let onEditTeammate: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onOpenChat) {
                HStack(spacing: 5) {
                    Image(systemName: "bubble.left")
                        .font(Theme.Glyph.smallButton)
                    Text("Open Chat")
                }
            }
            .buttonStyle(SecondaryButtonStyle())

            Spacer(minLength: 4)

            Button(action: onEditTeammate) {
                HStack(spacing: 5) {
                    Image(systemName: "slider.horizontal.3")
                        .font(Theme.Glyph.smallButton)
                    Text("Edit Teammate…")
                }
            }
            .buttonStyle(PrimaryButtonStyle())
        }
    }
}

private struct PopoverControlPill<Control: View>: View {
    @ViewBuilder let control: () -> Control
    @State private var hovering = false

    var body: some View {
        control()
            .font(Theme.rowTitle)
            .foregroundStyle(hovering ? Theme.text : Theme.text.opacity(0.9))
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(hovering ? Theme.hover : Theme.raised, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
            .onHover { hovering = $0 }
            .animation(Theme.quick, value: hovering)
    }
}

private struct PopoverMenuRow<Control: View>: View {
    let title: String
    @ViewBuilder let control: () -> Control

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.secondary)
            Spacer(minLength: 8)
            PopoverControlPill(control: control)
        }
    }
}
