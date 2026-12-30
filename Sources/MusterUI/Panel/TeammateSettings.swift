import AppKit
import MusterCore
import SwiftUI

struct TeammateSettings: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    let onMore: () -> Void
    @State private var draft: Agent
    @State private var showsMemory = false
    @State private var showsRoutines = false
    @State private var showsInstructions = false
    @State private var showsAvatarCustomizer = false
    @State private var showsLibrary: LibraryView.Section?

    init(agent: Agent, onMore: @escaping () -> Void) {
        self.agent = agent
        self.onMore = onMore
        _draft = State(initialValue: agent)
    }

    private var liveAgent: Agent {
        model.agent(agent.id) ?? agent
    }

    var body: some View {
        let live = liveAgent
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Button {
                    showsAvatarCustomizer.toggle()
                } label: {
                    AgentAvatar(agent: draft, size: 64)
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "pencil")
                                .font(Theme.Glyph.editBadge)
                                .foregroundStyle(Theme.userText)
                                .frame(width: 20, height: 20)
                                .background(Theme.userBubble, in: Circle())
                                .overlay(Circle().strokeBorder(Theme.sidebar, lineWidth: 2))
                        }
                }
                .buttonStyle(PressableStyle())
                .clickable()
                .help("Customize \(agent.name)'s avatar, eyes, style, and color")
                .popover(isPresented: $showsAvatarCustomizer, arrowEdge: .leading) {
                    AvatarCustomizerPopover(agent: $draft, onChange: commitAvatarChanges)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 4)

                PanelField(title: "Name", text: $draft.name, prompt: "Name")
                PanelField(title: "Role", text: $draft.role, prompt: "Short description")

                // The brain belongs to the live teammate, never to the delayed text draft.
                PanelGroup(title: "Brain") {
                    PanelMenuRow(symbol: "cpu", title: "Provider", value: model.provider(live.providerID)?.name ?? "None") {
                        ForEach(model.providers) { provider in
                            Button(provider.name) {
                                guard provider.id != live.providerID else { return }
                                model.selectBrain(for: live.id, providerID: provider.id,
                                                  model: model.preferredModel(for: provider.id))
                            }
                        }
                    }
                    PanelDivider()
                    HStack(spacing: 10) {
                        Image(systemName: "sparkle")
                            .font(Theme.Glyph.panelRow)
                            .foregroundStyle(Theme.secondary)
                            .frame(width: 18)
                        Text("Model")
                            .font(Theme.rowTitle)
                            .foregroundStyle(Theme.text)
                        Spacer(minLength: 6)
                        ModelPickerButton(providerID: live.providerID, selection: Binding(
                            get: { live.model },
                            set: { name in
                                guard model.agent(live.id)?.providerID == live.providerID else { return }
                                model.selectBrain(for: live.id, providerID: live.providerID, model: name)
                            }
                        ))
                        .id(live.providerID)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 38)
                    if model.provider(live.providerID)?.takesReasoningEffort == true {
                        PanelDivider()
                        // Written at once, like the menu under the message field, so the two agree.
                        PanelMenuRow(symbol: "brain", title: "Reasoning", value: live.reasoningEffort.title) {
                            ForEach(ReasoningEffort.allCases, id: \.self) { effort in
                                Button(effort.title) {
                                    var changed = live
                                    changed.reasoningEffort = effort
                                    model.updateAgent(changed)
                                }
                            }
                        }
                    }
                } accessory: {
                    BrainSwitchTip(agentID: live.id)
                }
                if let brain = LocalBrain(providerID: live.providerID), brain.personalUseOnly {
                    BrainAccessNote(brain: brain)
                        .padding(.horizontal, 4)
                        .padding(.top, -10)
                }
                PanelGroup(title: "If it fails") {
                    PanelMenuRow(
                        symbol: "arrow.triangle.2.circlepath", title: "Backup",
                        value: draft.backupProviderID.flatMap { id in model.provider(id).map { "\($0.name) · \(ModelName.display(draft.backupModel ?? $0.defaultModel))" } } ?? "None"
                    ) {
                        Button("None") { draft.backupProviderID = nil; draft.backupModel = nil }
                        Divider()
                        ForEach(model.providers.filter { $0.id != agent.providerID }) { provider in
                            Button(provider.name) {
                                draft.backupProviderID = provider.id
                                draft.backupModel = provider.defaultModel
                            }
                        }
                    }
                }

                PanelGroup(title: "On screen") {
                    PanelMenuRow(
                        symbol: "eye", title: "Model",
                        value: draft.computerProviderID.flatMap { id in
                            model.provider(id).map { "\($0.name) · \(ModelName.display(draft.computerModel ?? $0.defaultModel))" }
                        } ?? "Same brain"
                    ) {
                        Button("Same brain") {
                            draft.computerProviderID = nil
                            draft.computerModel = nil
                        }
                        Divider()
                        ForEach(model.computerUseProviders) { provider in
                            Button(provider.name) {
                                draft.computerProviderID = provider.id
                                draft.computerModel = model.preferredModel(for: provider.id)
                            }
                        }
                    }
                }

                PanelGroup(title: "Knows") {
                    PanelLinkRow(symbol: "text.alignleft", title: "Instructions", value: draft.instructions.isEmpty ? "None yet" : "\(draft.instructions.count) chars") {
                        showsInstructions = true
                    }
                    PanelDivider()
                    PanelLinkRow(symbol: "bookmark", title: "Memories", value: "\(model.memories(of: agent.id).count) kept") { showsMemory = true }
                    PanelDivider()
                    PanelLinkRow(symbol: "book.closed", title: "Skills", value: "\(model.skills(of: agent).count) assigned") { showsLibrary = .skills }
                    PanelDivider()
                    PanelLinkRow(symbol: "folder", title: "Folder", value: agent.projectURL?.lastPathComponent ?? "Its own") { chooseFolder() }
                }

                PanelGroup(title: "Does") {
                    PanelLinkRow(symbol: "clock", title: "Routines", value: "\(model.routines(of: agent.id).count) set") { showsRoutines = true }
                    PanelDivider()
                    PanelLinkRow(symbol: "puzzlepiece.extension", title: "Connectors", value: "\(model.connectors(of: agent).count) on") { showsLibrary = .connectors }
                    // Only with a choice to make: whose Gmail, Calendar and Drive it reads.
                    let accounts = model.googleAccounts.filter(\.isSignedIn)
                    if accounts.count > 1 {
                        PanelDivider()
                        PanelMenuRow(symbol: "person.crop.circle", title: "Google", value: model.googleAccount(for: draft)?.name ?? "None") {
                            ForEach(accounts) { account in
                                Button(account.email.map { "\(account.name) · \($0)" } ?? account.name) {
                                    model.setGoogleAccount(account.id, for: agent.id)
                                    draft.googleAccountID = model.agent(agent.id)?.googleAccountID
                                }
                            }
                        }
                    }
                }

                Button("More Settings…", action: onMore)
                    .buttonStyle(TextLinkStyle(color: Theme.secondary))
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 14)
        }
        .scrollIndicators(.never)
        // Keep the draft in sync when the teammate changes outside this panel (full editor,
        // Cloud computers tab, or header menu) so saving here never clobbers unrelated fields.
        .onChange(of: agent) { _, latest in
            guard latest.id == draft.id else {
                draft = latest
                return
            }
            draft.providerID = latest.providerID
            draft.model = latest.model
            draft.tint = latest.tint
            draft.look = latest.look
            draft.customLook = latest.customLook
            draft.project = latest.project
            draft.connectors = latest.connectors
            draft.daytonaEnabled = latest.daytonaEnabled
            draft.heartbeat = latest.heartbeat
            draft.trustsWeb = latest.trustsWeb
            draft.fullAccess = latest.fullAccess
            draft.holdsWork = latest.holdsWork
            draft.reasoningEffort = latest.reasoningEffort
            draft.googleAccountID = latest.googleAccountID
            draft.computerProviderID = latest.computerProviderID
            draft.computerModel = latest.computerModel
        }
        .task(id: live.providerID) {
            await model.loadModels(for: live.providerID)
            if let current = model.agent(live.id),
               current.providerID == live.providerID,
               current.model.isEmpty {
                let resolved = model.preferredModel(for: current.providerID)
                if !resolved.isEmpty {
                    model.selectBrain(for: current.id, providerID: current.providerID, model: resolved)
                }
            }
        }
        // Saved a moment after the typing stops, not on every key: saving writes the whole state.
        .task(id: draft) {
            guard draft.id == agent.id, hasPendingChanges else { return }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            commitDraft()
        }
        .onDisappear { commitDraft() }
        .sheet(isPresented: $showsMemory) { MemorySheet(agent: agent) }
        .sheet(isPresented: $showsRoutines) { RoutinesSheet(agent: agent) }
        // The library opens as its own page in the window, like Settings.
        .onChange(of: showsLibrary) { _, section in
            guard let section else { return }
            NotificationCenter.default.post(name: .musterShowLibrary, object: nil, userInfo: ["section": section.rawValue])
            showsLibrary = nil
        }
        .sheet(isPresented: $showsInstructions) {
            InstructionsSheet(name: agent.name, text: $draft.instructions)
        }
    }

    private var hasPendingChanges: Bool {
        guard let current = model.agent(agent.id) else { return false }
        let name = draft.name.trimmingCharacters(in: .whitespaces).isEmpty ? current.name : draft.name
        return name != current.name
            || draft.role != current.role
            || draft.backupProviderID != current.backupProviderID
            || draft.backupModel != current.backupModel
            || draft.computerProviderID != current.computerProviderID
            || draft.computerModel != current.computerModel
            || draft.instructions != current.instructions
    }

    /// Writes avatar appearance changes immediately so the sidebar and header preview live.
    private func commitAvatarChanges() {
        guard draft.id == agent.id, var saved = model.agent(agent.id) else { return }
        saved.tint = draft.tint
        saved.look = draft.look
        saved.eyeStyle = draft.eyeStyle
        saved.avatarFinish = draft.avatarFinish
        saved.customLook = draft.customLook
        model.updateAgent(saved)
    }

    /// Writes only the fields edited in this panel onto the latest live teammate record.
    private func commitDraft() {
        guard draft.id == agent.id, var saved = model.agent(agent.id), hasPendingChanges else { return }
        saved.name = draft.name.trimmingCharacters(in: .whitespaces).isEmpty ? saved.name : draft.name
        saved.role = draft.role
        saved.backupProviderID = draft.backupProviderID
        saved.backupModel = draft.backupModel
        saved.computerProviderID = draft.computerProviderID
        saved.computerModel = draft.computerModel
        saved.instructions = draft.instructions
        model.updateAgent(saved)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Work Here"
        panel.message = "\(agent.name) will read, edit and search in this folder."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.setProject(url, for: agent.id)
    }
}

/// The teammate's instructions, in a sheet big enough to write them.
private struct InstructionsSheet: View {
    let name: String
    @Binding var text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(name)'s instructions")
                .font(Theme.title)
                .foregroundStyle(Theme.text)
            Text("How it works, what it cares about, what it should never do. It reads these before every answer.")
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.secondary)
            TextEditor(text: $text)
                .font(Theme.body)
                .scrollContentBackground(.hidden)
                .padding(8)
                .panelCard(radius: 10)
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 520, height: 420)
        .sheetSurface()
    }
}
