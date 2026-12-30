import AppKit
import MusterCore
import SwiftUI

/// Studio editor sheet for a teammate's identity, brain, instructions, workspace, check-ins, and connectors.
/// Left rail holds who the teammate is (live 3D preview, name, role, shape and vibrant palette);
/// right pane switches cleanly between Behavior (brain, instructions, workspace, check-ins) and Connectors.
public struct AgentEditor: View {
    private enum Tab: String, CaseIterable, Identifiable {
        case behavior
        case connectors

        var id: String { rawValue }
        var title: String {
            switch self {
            case .behavior: "Behavior"
            case .connectors: "Connectors"
            }
        }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Namespace private var tabPill

    private let originalProviderID: UUID
    private let originalModel: String
    private let isNew: Bool
    private let onCreated: () -> Void

    @State private var agent: Agent
    @State private var selectedTab: Tab = .behavior

    private var canSave: Bool {
        !agent.name.trimmingCharacters(in: .whitespaces).isEmpty && !agent.model.isEmpty
    }

    private var activeConnectorCount: Int {
        agent.connectors.count + (agent.daytonaEnabled ? 1 : 0)
    }

    public init(agent: Agent, isNew: Bool = false, onCreated: @escaping () -> Void = {}) {
        self.originalProviderID = agent.providerID
        self.originalModel = agent.model
        self.isNew = isNew
        self.onCreated = onCreated
        _agent = State(initialValue: agent)
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                AgentIdentityRail(agent: $agent)
                    .frame(width: 332)
                    .frame(maxHeight: .infinity)
                    .background(Theme.sidebar)

                Rectangle()
                    .fill(Theme.hairline)
                    .frame(width: 1)

                VStack(spacing: 0) {
                    rightTopBar

                    Rectangle()
                        .fill(Theme.hairline)
                        .frame(height: 1)

                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            switch selectedTab {
                            case .behavior:
                                AgentBrainCard(
                                    originalProviderID: originalProviderID,
                                    originalModel: originalModel,
                                    agent: $agent
                                )
                                AgentInstructionsCard(instructions: $agent.instructions)
                                AgentWorkspaceCard(agent: $agent)
                                AgentCheckInsCard(agent: $agent)
                            case .connectors:
                                AgentConnectorsPane(
                                    agent: $agent,
                                    onConfigureDaytona: openDaytonaSettings
                                )
                            }
                        }
                        .padding(.horizontal, 22)
                        .padding(.vertical, 16)
                    }
                    .scrollIndicators(.automatic)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.canvas)
            }

            Rectangle()
                .fill(Theme.hairline)
                .frame(height: 1)

            AgentEditorFooter(
                isNew: isNew,
                canSave: canSave,
                onDelete: deleteTeammate,
                onCancel: { dismiss() },
                onSave: saveTeammate
            )
            .background(Theme.canvas)
        }
        .frame(width: Theme.teammateEditor.width, height: Theme.teammateEditor.height)
        .sheetSurface()
        // A sheet sits outside the window's still faces; keeping avatars still avoids idle CPU,
        // while the hero stage's `.gazeBlock()` wakes the preview smoothly when the pointer enters.
        .environment(\.avatarsStill, true)
    }

    private var rightTopBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(agent.name.trimmingCharacters(in: .whitespaces).isEmpty ? (isNew ? "New Teammate" : "Unnamed") : agent.name)
                    .font(Theme.title)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if !agent.role.trimmingCharacters(in: .whitespaces).isEmpty {
                        Text(agent.role)
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                        Text("·")
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.tertiary)
                    }
                    ModelChip(model: agent.model, provider: model.provider(agent.providerID)?.name)
                }
            }

            Spacer(minLength: 12)

            HStack(spacing: 2) {
                ForEach(Tab.allCases) { tab in
                    EditorTabButton(
                        title: tab.title,
                        count: tab == .connectors && activeConnectorCount > 0 ? activeConnectorCount : nil,
                        isSelected: selectedTab == tab,
                        pill: tabPill
                    ) {
                        withAnimation(Theme.settle) { selectedTab = tab }
                    }
                }
            }
            .padding(3)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 1)
            )
        }
        .padding(.horizontal, 22)
        .frame(height: 58)
    }
}

// MARK: - Actions

private extension AgentEditor {
    func deleteTeammate() {
        Removal.teammate(agent, from: model) { dismiss() }.ask()
    }

    func saveTeammate() {
        if isNew {
            let added = model.addAgent(agent)
            onCreated()
            dismiss()
            model.greetNewTeammate(added.id)
        } else {
            model.updateAgent(agent)
            dismiss()
        }
    }

    func openDaytonaSettings() {
        dismiss()
        NotificationCenter.default.post(
            name: .musterShowSettings,
            object: nil,
            userInfo: ["tab": SettingsView.Tab.daytona.rawValue]
        )
    }
}

// MARK: - Left Studio Rail

private struct AgentIdentityRail: View {
    @Environment(\.colorScheme) private var scheme
    @Binding var agent: Agent
    @State private var showingCustomizer = false
    @FocusState private var focusedField: Field?

    private enum Field { case name, role }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                heroStage

                VStack(alignment: .leading, spacing: 10) {
                    EditorTextField(
                        label: "Name",
                        prompt: "e.g. Copy Writer",
                        text: $agent.name,
                        focused: $focusedField,
                        tag: .name
                    )
                    EditorTextField(
                        label: "Role",
                        prompt: "e.g. Inbox and invoices",
                        text: $agent.role,
                        focused: $focusedField,
                        tag: .role
                    )
                }

                VStack(alignment: .leading, spacing: 10) {
                    LookPicker(agent: $agent)

                    Rectangle()
                        .fill(Theme.hairline)
                        .frame(height: 1)

                    TintPicker(selection: $agent.tint, finish: agent.resolvedFinish)
                }
                .padding(12)
                .background(Theme.composer, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 1)
                )
            }
            .padding(18)
        }
        .scrollIndicators(.never)
    }

    private var heroStage: some View {
        let accent = Theme.avatarColor(agent.tint, finish: agent.resolvedFinish)
        return ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(
                    RadialGradient(
                        colors: [
                            accent.opacity(scheme == .dark ? 0.28 : 0.18),
                            accent.opacity(scheme == .dark ? 0.08 : 0.05),
                        ],
                        center: .center,
                        startRadius: 8,
                        endRadius: 150
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 1)
                )

            AgentAvatar(agent: agent, size: 78)
                .contentShape(Circle())
                .onTapGesture { showingCustomizer.toggle() }
                .clickable()
                .help("Customize avatar style, shape, eyes, and color")
        }
        .frame(height: 136)
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 4) {
                StageIconButton(symbol: "shuffle", help: "Shuffle character, eyes, and color") {
                    agent.look = Look.allCases.randomElement() ?? agent.look
                    agent.eyeStyle = EyeStyle.allCases.randomElement() ?? .classic
                    agent.tint = Tint.allCases.randomElement() ?? agent.tint
                    agent.customLook = nil
                }
                StageIconButton(symbol: "slider.horizontal.3", help: "Customize style & eyes") {
                    showingCustomizer.toggle()
                }
                .popover(isPresented: $showingCustomizer, arrowEdge: .trailing) {
                    AvatarCustomizerPopover(agent: $agent)
                }
            }
            .padding(8)
        }
        .overlay(alignment: .bottomLeading) {
            Button {
                showingCustomizer.toggle()
            } label: {
                Text("\(agent.resolvedFinish.title) · \(agent.resolvedEyeStyle.title)")
                    .font(Theme.caption.weight(.medium))
                    .foregroundStyle(Theme.secondary)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(Theme.canvas.opacity(scheme == .dark ? 0.65 : 0.8), in: Capsule())
                    .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
            }
            .buttonStyle(PressableStyle())
            .clickable()
            .help("Change finish and eye style")
            .padding(8)
        }
        .gazeBlock()
    }
}

private struct StageIconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(Theme.Glyph.smallButton)
                .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                .frame(width: 26, height: 26)
                .background(
                    (hovering ? Theme.hover : Theme.canvas.opacity(scheme == .dark ? 0.65 : 0.8)),
                    in: Circle()
                )
                .overlay(Circle().strokeBorder(Theme.hairline, lineWidth: 1))
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct EditorTextField<Tag: Hashable>: View {
    let label: String
    let prompt: String
    @Binding var text: String
    var focused: FocusState<Tag?>.Binding
    let tag: Tag

    private var isFocused: Bool { focused.wrappedValue == tag }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(Theme.caption.weight(.medium))
                .foregroundStyle(Theme.secondary)
                .padding(.leading, 2)
            TextField("", text: $text, prompt: Text(prompt).foregroundStyle(Theme.tertiary))
                .textFieldStyle(.plain)
                .font(Theme.field)
                .foregroundStyle(Theme.text)
                .focused(focused, equals: tag)
                .focusEffectDisabled()
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(Theme.composer, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(isFocused ? Theme.focusRing : Theme.hairlineStrong, lineWidth: 1)
                )
                .animation(Theme.quick, value: isFocused)
        }
    }
}

// MARK: - Right Pane: Behavior Cards

private struct AgentBrainCard: View {
    @Environment(AppModel.self) private var model

    let originalProviderID: UUID
    let originalModel: String
    @Binding var agent: Agent

    private var brainChanged: Bool {
        agent.providerID != originalProviderID || agent.model != originalModel
    }

    var body: some View {
        EditorCard {
            HStack {
                Text("Brain")
                    .font(Theme.cardTitle)
                    .foregroundStyle(Theme.text)
                Spacer()
                BrainSwitchTip(agentID: agent.id, emphasized: brainChanged)
            }
        } content: {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Text("Provider")
                            .font(Theme.rowTitle)
                            .foregroundStyle(Theme.secondary)
                        Spacer(minLength: 6)
                        Menu {
                            ForEach(model.providers) { provider in
                                Button {
                                    let old = agent.providerID
                                    agent.providerID = provider.id
                                    handleProviderChange(old, provider.id)
                                } label: {
                                    if provider.id == agent.providerID {
                                        Label(provider.name, systemImage: "checkmark")
                                    } else {
                                        Text(provider.name)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text(model.provider(agent.providerID)?.name ?? "Choose")
                                    .font(Theme.rowTitle)
                                    .foregroundStyle(Theme.text)
                                    .lineLimit(1)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(Theme.Glyph.chevron)
                                    .foregroundStyle(Theme.tertiary)
                            }
                        }
                        .menuStyle(.button)
                        .buttonStyle(.quiet)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .clickable()
                    }
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: 38)

                    Rectangle()
                        .fill(Theme.hairline)
                        .frame(width: 1, height: 22)

                    HStack(spacing: 8) {
                        Text("Model")
                            .font(Theme.rowTitle)
                            .foregroundStyle(Theme.secondary)
                        Spacer(minLength: 6)
                        ModelPickerButton(providerID: agent.providerID, selection: $agent.model)
                    }
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: 38)
                }

                if let brain = LocalBrain(providerID: agent.providerID), brain.personalUseOnly {
                    Rectangle().fill(Theme.hairline).frame(height: 1)
                    BrainAccessNote(brain: brain)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                }
            }
        }
    }

    private func handleProviderChange(_ oldValue: UUID, _ newValue: UUID) {
        agent.model = model.preferredModel(for: newValue)
        if LocalBrain(providerID: newValue)?.requiresFullAccess == true {
            agent.fullAccess = true
            agent.trustsWeb = true
        } else if LocalBrain(providerID: oldValue)?.requiresFullAccess == true {
            // Leaving Claude Code drops the full access it required.
            agent.fullAccess = false
            agent.trustsWeb = false
        }
    }
}

private struct AgentInstructionsCard: View {
    @Binding var instructions: String

    var body: some View {
        EditorCard {
            HStack {
                Text("Instructions")
                    .font(Theme.cardTitle)
                    .foregroundStyle(Theme.text)
                Spacer()
                Text("System prompt")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
            }
        } content: {
            ZStack(alignment: .topLeading) {
                if instructions.isEmpty {
                    Text("How it thinks and writes…")
                        .font(Theme.body)
                        .foregroundStyle(Theme.tertiary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $instructions)
                    .font(Theme.body)
                    .foregroundStyle(Theme.text)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(minHeight: 102, maxHeight: 164)
            }
        }
    }
}

private struct AgentWorkspaceCard: View {
    @Binding var agent: Agent

    private var footerText: String {
        let commands = agent.fullAccess ? "Full access to commands." : "Commands ask first."
        if let project = agent.projectURL {
            return "Works in \(project.lastPathComponent). \(commands)"
        }
        return "Files stay in its folder. \(commands)"
    }

    var body: some View {
        EditorCard(footer: footerText) {
            Text("Workspace")
                .font(Theme.cardTitle)
                .foregroundStyle(Theme.text)
        } content: {
            VStack(spacing: 0) {
                EditorRow("Folder") {
                    if let project = agent.projectURL {
                        HStack(spacing: 8) {
                            Label(project.lastPathComponent, systemImage: "folder")
                                .font(Theme.rowDetail)
                                .foregroundStyle(Theme.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(project.path)
                            Menu("Change") {
                                Button("Choose Project…", action: chooseProject)
                                Button("Use Its Own", action: clearProject)
                            }
                            .fixedSize()
                        }
                    } else {
                        HStack(spacing: 8) {
                            Text("Its own")
                                .font(Theme.rowDetail)
                                .foregroundStyle(Theme.secondary)
                            Button("Choose Project…", action: chooseProject)
                                .buttonStyle(.pill)
                        }
                    }
                }

                Rectangle().fill(Theme.hairline).frame(height: 1)

                EditorRow("Read web freely") {
                    Toggle("Read web freely", isOn: $agent.trustsWeb)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .disabled(LocalBrain(providerID: agent.providerID)?.requiresFullAccess == true)
                }

                Rectangle().fill(Theme.hairline).frame(height: 1)

                EditorRow(
                    "Approve handoffs first",
                    help: "Review answers before they go back to another teammate."
                ) {
                    Toggle("Approve handoffs first", isOn: $agent.holdsWork)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }
        }
    }

    private func chooseProject() {
        if let folder = ProjectPicker.choose(for: agent) {
            agent.project = folder.resolvingSymlinksInPath().standardizedFileURL.path
        }
    }

    private func clearProject() {
        agent.project = nil
    }
}

private struct AgentCheckInsCard: View {
    @Binding var agent: Agent

    private var heartbeatEnabled: Binding<Bool> {
        Binding(
            get: { agent.heartbeat != nil },
            set: { agent.heartbeat = $0 ? (agent.heartbeat ?? Heartbeat()) : nil }
        )
    }

    private var cadenceMinutes: Binding<Int> {
        Binding(
            get: { agent.heartbeat?.everyMinutes ?? 60 },
            set: { agent.heartbeat?.everyMinutes = $0 }
        )
    }

    var body: some View {
        EditorCard(
            footer: "Checks open work on a schedule."
        ) {
            Text("Check-ins")
                .font(Theme.cardTitle)
                .foregroundStyle(Theme.text)
        } content: {
            VStack(spacing: 0) {
                EditorRow("Auto check-in") {
                    Toggle("Auto check-in", isOn: heartbeatEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }

                if agent.heartbeat != nil {
                    Rectangle().fill(Theme.hairline).frame(height: 1)

                    EditorRow("Every") {
                        Picker("", selection: cadenceMinutes) {
                            ForEach([15, 30, 60, 120, 240, 480], id: \.self) { minutes in
                                Text(cadenceLabel(for: minutes)).tag(minutes)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }

                    Rectangle().fill(Theme.hairline).frame(height: 1)

                    EditorRow("Quiet hours") {
                        HStack(spacing: 6) {
                            HourPicker(selection: hourBinding(\.quietFrom))
                            Text("to")
                                .font(Theme.rowDetail)
                                .foregroundStyle(Theme.secondary)
                            HourPicker(selection: hourBinding(\.quietUntil))
                        }
                    }
                }
            }
            .animation(Theme.settle, value: agent.heartbeat != nil)
        }
    }

    private func cadenceLabel(for minutes: Int) -> String {
        minutes < 60 ? "\(minutes) minutes" : minutes == 60 ? "1 hour" : "\(minutes / 60) hours"
    }

    private func hourBinding(_ end: WritableKeyPath<Heartbeat, Int>) -> Binding<Int> {
        Binding(
            get: { agent.heartbeat?[keyPath: end] ?? 0 },
            set: { agent.heartbeat?[keyPath: end] = $0 }
        )
    }
}

private struct HourPicker: View {
    @Binding var selection: Int

    var body: some View {
        Picker("", selection: $selection) {
            ForEach(0..<24, id: \.self) { hour in
                Text(String(format: "%02d:00", hour)).tag(hour)
            }
        }
        .labelsHidden()
        .fixedSize()
    }
}

// MARK: - Right Pane: Connectors

private struct AgentConnectorsPane: View {
    @Environment(AppModel.self) private var model
    @Binding var agent: Agent
    let onConfigureDaytona: () -> Void
    @State private var query = ""

    private var namePossessive: String {
        agent.name.isEmpty ? "this teammate's" : "\(agent.name)'s"
    }

    private var filteredConnectors: [Connector] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return model.connectors }
        return model.connectors.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            EditorCard {
                Text("Cloud Computer")
                    .font(Theme.cardTitle)
                    .foregroundStyle(Theme.text)
            } content: {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 10) {
                        Image(systemName: "cloud")
                            .font(Theme.Glyph.panelRow)
                            .foregroundStyle(Theme.secondary)
                            .frame(width: 26, height: 26)
                            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Daytona cloud computer")
                                .font(Theme.rowTitle)
                                .foregroundStyle(Theme.text)
                            Text("Remote sandbox")
                                .font(Theme.caption)
                                .foregroundStyle(Theme.secondary)
                        }
                        Spacer(minLength: 8)
                        Toggle("Daytona cloud computer", isOn: $agent.daytonaEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    if !model.offersTools(to: agent) {
                        Rectangle().fill(Theme.hairline).frame(height: 1)
                        Text("This brain is chat-only. Daytona setup still asks for approval, but using the computer from chat needs a brain with Muster tools.")
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                    }

                    if !model.hasDaytonaAPIKey {
                        Rectangle().fill(Theme.hairline).frame(height: 1)
                        HStack {
                            Button("Configure Daytona in Settings", action: onConfigureDaytona)
                                .buttonStyle(.textLink)
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                }
            }

            EditorCard(
                footer: "Writes and sends always ask first."
            ) {
                HStack(spacing: 8) {
                    Text("Apps")
                        .font(Theme.cardTitle)
                        .foregroundStyle(Theme.text)
                    if !model.connectors.isEmpty {
                        Text("\(agent.connectors.count) of \(model.connectors.count) on")
                            .font(Theme.caption.monospacedDigit())
                            .foregroundStyle(Theme.tertiary)
                    }
                    Spacer()
                    if model.connectors.count > 5 {
                        HStack(spacing: 5) {
                            Image(systemName: "magnifyingglass")
                                .font(Theme.Glyph.menuSearch)
                                .foregroundStyle(Theme.tertiary)
                            TextField("Filter", text: $query)
                                .textFieldStyle(.plain)
                                .font(Theme.smallDetail)
                                .frame(width: 112)
                            if !query.isEmpty {
                                Button { query = "" } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(Theme.Glyph.clearField)
                                        .foregroundStyle(Theme.tertiary)
                                }
                                .buttonStyle(.quiet)
                            }
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(Theme.raised, in: Capsule())
                        .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
                    }
                }
            } content: {
                if model.connectors.isEmpty {
                    HStack {
                        Text("No connectors yet.")
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.secondary)
                        Spacer()
                        SettingsLink { Text("Add in Settings") }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                } else if filteredConnectors.isEmpty {
                    Text("No connectors match “\(query)”.")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.tertiary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(filteredConnectors.enumerated()), id: \.element.id) { index, connector in
                            if index > 0 {
                                Rectangle().fill(Theme.hairline).frame(height: 1)
                            }
                            ConnectorAssignment(
                                connector: connector,
                                isOn: connectorBinding(connector),
                                allowsReadOnly: readOnlyBinding(connector)
                            )
                        }
                    }
                }
            }
        }
    }

    private func connectorBinding(_ connector: Connector) -> Binding<Bool> {
        Binding(
            get: { agent.connectors.contains { $0.connectorID == connector.id } },
            set: { isOn in
                if isOn {
                    guard !agent.connectors.contains(where: { $0.connectorID == connector.id }) else { return }
                    agent.connectors.append(AgentConnector(connectorID: connector.id))
                } else {
                    agent.connectors.removeAll { $0.connectorID == connector.id }
                }
            }
        )
    }

    private func readOnlyBinding(_ connector: Connector) -> Binding<Bool> {
        Binding(
            get: { agent.connectors.first { $0.connectorID == connector.id }?.allowsReadOnly ?? false },
            set: { allowsReadOnly in
                guard let index = agent.connectors.firstIndex(where: { $0.connectorID == connector.id }) else { return }
                agent.connectors[index].allowsReadOnly = allowsReadOnly
            }
        )
    }
}

// MARK: - Shared Chrome & Cards

private struct EditorTabButton: View {
    let title: String
    let count: Int?
    let isSelected: Bool
    let pill: Namespace.ID
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(Theme.control)
                    .foregroundStyle(isSelected || hovering ? Theme.text : Theme.secondary)
                if let count {
                    Text("\(count)")
                        .font(Theme.count)
                        .foregroundStyle(isSelected ? Theme.text : Theme.tertiary)
                        .padding(.horizontal, 5)
                        .frame(minWidth: 17, minHeight: 16)
                        .background(
                            (isSelected ? Theme.hover : Theme.canvas.opacity(0.6)),
                            in: Capsule()
                        )
                }
            }
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Theme.composer)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Theme.hairlineStrong, lineWidth: 0.75)
                        )
                        .matchedGeometryEffect(id: "editorTab", in: pill)
                } else if hovering {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Theme.hover)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct EditorCard<Header: View, Content: View>: View {
    var footer: String? = nil
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            header()
                .padding(.horizontal, 2)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.raised.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            if let footer, !footer.isEmpty {
                Text(footer)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2)
            }
        }
    }
}

private struct EditorRow<Trailing: View>: View {
    let title: String
    var help: String? = nil
    @ViewBuilder let trailing: () -> Trailing

    init(_ title: String, help: String? = nil, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.help = help
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(Theme.rowTitle)
                .foregroundStyle(Theme.text)
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 38)
        .help(help ?? "")
    }
}

/// Bottom action strip: Delete, Cancel, and Save.
private struct AgentEditorFooter: View {
    let isNew: Bool
    let canSave: Bool
    let onDelete: () -> Void
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if !isNew {
                Button(role: .destructive, action: onDelete) {
                    Label("Delete Teammate…", systemImage: "trash")
                        .foregroundStyle(Theme.danger)
                }
                .buttonStyle(SecondaryButtonStyle())
            }
            Spacer()
            Button("Cancel", role: .cancel, action: onCancel)
                .buttonStyle(SecondaryButtonStyle())
                .keyboardShortcut(.cancelAction)
            Button(isNew ? "Create" : "Save", action: onSave)
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }
}

// MARK: - Pickers & Connector Row

/// One connector in the editor: icon, name, read-only trust menu, and switch, with full-row hover.
private struct ConnectorAssignment: View {
    let connector: Connector
    @Binding var isOn: Bool
    @Binding var allowsReadOnly: Bool
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            ConnectorIcon(connector: connector, size: 20)
            Text(connector.name)
                .font(Theme.rowTitle)
                .foregroundStyle(Theme.text)
                .lineLimit(1)
            Spacer(minLength: 8)
            Menu {
                Picker("Read-only tools", selection: $allowsReadOnly) {
                    Text("Ask before reading").tag(false)
                    Text("Read without asking").tag(true)
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 4) {
                    Text(allowsReadOnly ? "Reads freely" : "Asks first")
                        .font(Theme.smallDetail)
                        .foregroundStyle(Theme.secondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(Theme.Glyph.chevron)
                        .foregroundStyle(Theme.tertiary)
                }
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(Theme.hover.shown(when: hovering), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .menuStyle(.button)
            .buttonStyle(.quiet)
            .menuIndicator(.hidden)
            .fixedSize()
            .clickable()
            .help("Whether \(connector.name)'s read-only tools ask you first")
            .accessibilityLabel("Read-only tools of \(connector.name)")
            .opacity(isOn ? 1 : 0)
            .disabled(!isOn)
            Toggle(connector.name, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 42)
        .background(Theme.hover.shown(when: hovering))
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .animation(Theme.quick, value: isOn)
    }
}

/// Two rows of six vibrant colors in spectrum order; the chosen one gets a concentric ring.
private struct TintPicker: View {
    private static let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 6)
    @Binding var selection: Tint
    let finish: AvatarFinish

    var body: some View {
        LazyVGrid(columns: Self.columns, spacing: 8) {
            ForEach(Tint.paletteOrder, id: \.self) { tint in
                TintSwatchButton(tint: tint, finish: finish, isSelected: selection == tint) {
                    selection = tint
                }
            }
        }
        .animation(Theme.quick, value: selection)
    }
}

private struct TintSwatchButton: View {
    let tint: Tint
    let finish: AvatarFinish
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let color = Theme.avatarColor(tint, finish: finish)
        Button(action: action) {
            Circle()
                .fill(color)
                .frame(width: 20, height: 20)
                .padding(3.5)
                .overlay(
                    Circle()
                        .strokeBorder(color.opacity(isSelected ? 1 : hovering ? 0.5 : 0), lineWidth: 1.75)
                )
                .frame(maxWidth: .infinity)
                .frame(height: 28)
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help(tint.displayName)
        .accessibilityLabel(tint.displayName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Two rows of six silhouettes in the teammate's color, plus custom SVG/JSON import.
/// Uses a fixed preview ID so every tile hits `FurCache` and `FacePictures.stillFace` without churn.
private struct LookPicker: View {
    private static let previewID = UUID(uuidString: "00000000-0000-4000-8000-000000000101")!
    private static let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 6)

    @Binding var agent: Agent
    @State private var hoveringAdd = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Avatar")
                    .font(Theme.caption.weight(.medium))
                    .foregroundStyle(Theme.secondary)
                Spacer()
                if let custom = agent.customLook {
                    Text(custom.name)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.tertiary)
                        .lineLimit(1)
                }
                Menu {
                    Button("Paste Avatar", action: pasteAvatar)
                    Button("Import Avatar File…", action: importAvatarFromFile)
                    if agent.customLook != nil {
                        Divider()
                        Button("Use \(agent.look.rawValue.capitalized) Again") {
                            agent.customLook = nil
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "plus")
                            .font(Theme.Glyph.smallButton)
                        Text("Import")
                            .font(Theme.caption.weight(.medium))
                    }
                    .foregroundStyle(hoveringAdd ? Theme.text : Theme.secondary)
                    .padding(.horizontal, 7)
                    .frame(height: 22)
                    .background(Theme.hover.shown(when: hoveringAdd), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .menuStyle(.button)
                .buttonStyle(.quiet)
                .menuIndicator(.hidden)
                .fixedSize()
                .onHover { hoveringAdd = $0 }
                .animation(Theme.quick, value: hoveringAdd)
                .clickable()
                .help("Bring in a character shape in the open avatar format")
                .accessibilityLabel("Import a character")
            }

            LazyVGrid(columns: Self.columns, spacing: 6) {
                ForEach(Look.allCases, id: \.self) { look in
                    LookTileButton(
                        preview: previewAgent(look: look, custom: nil),
                        selected: agent.customLook == nil && agent.look == look,
                        label: look.rawValue.capitalized
                    ) {
                        selectBuiltIn(look)
                    }
                }
            }
        }
        .animation(Theme.quick, value: agent.look)
        .animation(Theme.quick, value: agent.customLook)
    }
}

private extension LookPicker {
    func previewAgent(look: Look, custom: CustomLook?) -> Agent {
        Agent(
            id: Self.previewID, name: "", providerID: Self.previewID, model: "",
            tint: agent.tint, look: look, eyeStyle: agent.resolvedEyeStyle,
            avatarFinish: agent.avatarFinish, customLook: custom
        )
    }

    func selectBuiltIn(_ look: Look) {
        agent.look = look
        agent.customLook = nil
    }

    func pasteAvatar() {
        importAvatar(from: NSPasteboard.general.string(forType: .string).map { Data($0.utf8) })
    }

    func importAvatarFromFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = "Choose an avatar saved as JSON: one outline and its eyes."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importAvatar(from: try? Data(contentsOf: url))
    }

    func importAvatar(from data: Data?) {
        guard let data else { return }
        do {
            agent.customLook = try CustomLook.read(data)
        } catch {
            let alert = NSAlert()
            alert.messageText = "That file is not an avatar"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}

private struct LookTileButton: View {
    let preview: Agent
    let selected: Bool
    let label: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            AgentAvatar(agent: preview, size: 26, gaze: .zero)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(
                    (selected ? Theme.selected : Theme.hover).shown(when: selected || hovering),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Theme.hairlineStrong.shown(when: selected), lineWidth: 1)
                )
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Picks a folder of the person's for a teammate to work in.
enum ProjectPicker {
    @MainActor
    static func choose(for agent: Agent) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "\(agent.name.isEmpty ? "The teammate" : agent.name) will read and edit files in this folder. Commands still ask you first."
        if let current = agent.projectURL { panel.directoryURL = current.deletingLastPathComponent() }
        return panel.runModal() == .OK ? panel.url : nil
    }
}
