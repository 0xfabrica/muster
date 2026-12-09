import AppKit
import MusterCore
import SwiftUI

struct ChatHeader: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    let isWorking: Bool
    @Binding var showsPanel: Bool
    let onEdit: () -> Void
    @State private var showsMemory = false
    @State private var showsRoutines = false

    var body: some View {
        HStack(spacing: 10) {
            AgentAvatar(agent: agent, size: 24, mood: isWorking ? .working : .idle)
            Text(agent.name)
                .font(Theme.title)
                .foregroundStyle(Theme.text)
            BrainMenu(agent: agent)
            if let project = agent.projectURL {
                ProjectMenu(agent: agent) { hovering in
                    HStack(spacing: 4) {
                        Image(systemName: "folder")
                        Text(project.lastPathComponent).lineLimit(1)
                        Image(systemName: "chevron.down").font(Theme.Glyph.menuChevron)
                    }
                    .font(Theme.headerMenu)
                    .foregroundStyle(hovering ? Theme.secondary : Theme.tertiary)
                    .padding(.horizontal, 6)
                    .frame(height: 22)
                    .background(hovering ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            Spacer()
            // The window's tools in one glass capsule, the way macOS groups a toolbar.
            HStack(spacing: -4) {
                ChromeButton(symbol: "bookmark", help: "What \(agent.name) remembers") { showsMemory = true }
                    .sheet(isPresented: $showsMemory) { MemorySheet(agent: agent) }
                ChromeButton(symbol: "clock", help: "\(agent.name)'s routines") { showsRoutines = true }
                    .sheet(isPresented: $showsRoutines) { RoutinesSheet(agent: agent) }
                MoreMenu(agent: agent, onEdit: onEdit)
                ChromeButton(
                    symbol: "sidebar.right",
                    help: showsPanel ? "Hide \(agent.name)'s panel" : "Show \(agent.name)'s panel",
                    isOn: showsPanel
                ) { showsPanel.toggle() }
            }
            .padding(.horizontal, 2)
            .glassSurface(Capsule(), fallback: .clear)
        }
        .padding(.leading, 22)
        .padding(.trailing, 14)
        .frame(height: Theme.titleBand)
        .task(id: agent.providerID) { await model.loadModels(for: agent.providerID) }
        .background(WindowDragArea())
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.hairline).frame(height: 1)
        }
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
                let space = model.workspace(for: agent.id)
                try? space.prepare()
                NSWorkspace.shared.open(space.root)
            }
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
            let kept = model.memories(of: agent.id).count + model.crewMemories.count
            Button(kept > 0 ? "Clear Conversation (Keeps \(kept) \(kept == 1 ? "Memory" : "Memories"))" : "Clear Conversation") {
                model.clearConversation(agent.id)
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(Theme.Glyph.menuButton)
                .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                .frame(width: 28, height: 28)
                .background(hovering ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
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

/// Which brain this teammate runs on. The point of a mixed crew, so it is always visible, quietly.
/// The brain in the chat header, as a menu: another provider or model in one click. A provider
/// with no key yet shows it, so picking it is never a surprise.
private struct BrainMenu: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    @State private var hovering = false

    private func models(for provider: ProviderConfig) -> [String] {
        var names = model.modelChoices(for: provider.id)
        if LocalBrain(providerID: provider.id) == .codex, names.isEmpty {
            names = [""]
        }
        if provider.id == agent.providerID, !agent.model.isEmpty, !names.contains(agent.model) {
            names.insert(agent.model, at: 0)
        }
        return names
    }

    /// The names the account actually has, once the provider answered; nil before that or when it
    /// could not say. A model outside the list is still shown, disabled, so a plan's gaps are visible.
    private func offered(_ provider: ProviderConfig) -> Set<String>? {
        if provider.id == ChatGPTPlan.providerID {
            return model.chatGPTAvailableModelIDs
        }
        guard let names = model.offeredModels[provider.id], !names.isEmpty else { return nil }
        return Set(names)
    }

    private func unavailable(_ name: String, in provider: ProviderConfig) -> Bool {
        // Local CLIs accept aliases and custom IDs that are not exposed through a remote model list.
        if LocalBrain(providerID: provider.id) != nil { return false }
        if provider.id == ChatGPTPlan.providerID, name == ChatGPTPlan.latestModel { return false }
        guard let offered = offered(provider) else { return false }
        return !offered.contains(name)
    }

    private func displayName(for name: String, in provider: ProviderConfig) -> String {
        model.displayModel(for: name, providerID: provider.id)
    }

    private func sectionTitle(for provider: ProviderConfig) -> String {
        if provider.id == ChatGPTPlan.providerID {
            if !ready(provider) { return "\(provider.name) · not signed in" }
            if let tier = model.chatGPTLink?.planTier { return "\(provider.name) · \(tier.title)" }
            return provider.name
        }
        return ready(provider) ? provider.name : "\(provider.name) · no key yet"
    }

    /// One provider's models, each a toggle so the menu keeps its checkmark in the gutter and
    /// the provider's mark beside the name.
    @ViewBuilder
    private func choices(for provider: ProviderConfig) -> some View {
        ForEach(models(for: provider), id: \.self) { name in
            let missing = unavailable(name, in: provider)
            let label = displayName(for: name, in: provider)
            Toggle(isOn: Binding(
                get: { provider.id == agent.providerID && name == agent.model },
                set: { _ in
                    var changed = agent
                    changed.providerID = provider.id
                    changed.model = name
                    model.updateAgent(changed)
                }
            )) {
                if let mark = provider.brand.flatMap({ BrandImages.menuImage(for: $0) }) {
                    Label { Text(label) } icon: { Image(nsImage: mark) }
                } else {
                    Text(label)
                }
                if missing {
                    Text(provider.id == ChatGPTPlan.providerID ? "Not on your ChatGPT plan" : "Not available with this sign-in")
                }
            }
            .disabled(missing)
        }
    }

    private func ready(_ provider: ProviderConfig) -> Bool {
        if provider.requiresKey { return !model.apiKey(for: provider.id).isEmpty }
        if provider.id == ChatGPTPlan.providerID { return model.isChatGPTSignedIn }
        return true
    }

    var body: some View {
        // Brains ready to use first; the rest wait in one submenu, named for what they need, so
        // a long list of providers never buries the ones that work.
        let shown = model.providers.filter { !models(for: $0).isEmpty }
        let usable = shown.filter { ready($0) || $0.id == agent.providerID }
        let waiting = shown.filter { !ready($0) && $0.id != agent.providerID }
        let impact = model.brainSwitchImpact(for: agent.id)
        Menu {
            if impact.isSignificant {
                Section("Switching drops prompt cache (~\(UsageSettings.short(impact.tokens)) tokens re-read)") {
                    if impact.canCompact {
                        Button("Compact Chat First (0 tokens)") {
                            model.compactNow(agent.id)
                        }
                    }
                }
            }
            ForEach(usable) { provider in
                Section(sectionTitle(for: provider)) {
                    choices(for: provider)
                }
            }
            if !waiting.isEmpty {
                Divider()
                Menu("Needs a key or sign-in") {
                    ForEach(waiting) { provider in
                        Section(provider.name) { choices(for: provider) }
                    }
                }
            }
            Divider()
            Button("Manage Brains…") {
                NotificationCenter.default.post(
                    name: .musterShowSettings, object: nil,
                    userInfo: ["tab": SettingsView.Tab.brains.rawValue]
                )
            }
        } label: {
            HStack(spacing: 3) {
                if let brand = model.provider(agent.providerID)?.brand, let mark = BrandImages.menuImage(for: brand, side: 12) {
                    Image(nsImage: mark)
                        .renderingMode(mark.isTemplate ? .template : .original)
                        .padding(.trailing, 2)
                }
                Text(model.displayModel(for: agent))
                Image(systemName: "chevron.down").font(Theme.Glyph.menuChevron)
            }
            .font(Theme.headerMenu)
            .foregroundStyle(hovering ? Theme.secondary : Theme.tertiary)
            .padding(.horizontal, 6)
            .frame(height: 22)
            .background(hovering ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(.quiet)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .clickable()
        .help(impact.isSignificant
            ? "\(agent.model) via \(model.provider(agent.providerID)?.name ?? "no provider"). Click for another brain (switching re-reads ~\(UsageSettings.short(impact.tokens)) tokens uncached)."
            : "\(agent.model) via \(model.provider(agent.providerID)?.name ?? "no provider"). Click for another brain.")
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
