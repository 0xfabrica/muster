import AppKit
import MusterCore
import SwiftUI

/// Full editor sheet for a teammate's identity, brain, workspace, check-ins, connectors, and prompt.
/// Structured as small dedicated section views so each form group stays isolated and scannable.
public struct AgentEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private let originalProviderID: UUID
    private let originalModel: String
    /// Taller than the sheet on purpose when a snapshot has to show every section.
    private let height: CGFloat

    @State private var agent: Agent

    private var canSave: Bool {
        !agent.name.trimmingCharacters(in: .whitespaces).isEmpty && !agent.model.isEmpty
    }

    public init(agent: Agent, height: CGFloat = 760) {
        self.originalProviderID = agent.providerID
        self.originalModel = agent.model
        self.height = height
        _agent = State(initialValue: agent)
    }

    public var body: some View {
        VStack(spacing: 0) {
            AgentEditorHeader(
                agent: $agent,
                providerName: model.provider(agent.providerID)?.name
            )

            Form {
                AgentIdentitySection(agent: $agent)
                AgentBrainSection(
                    agent: $agent,
                    originalProviderID: originalProviderID,
                    originalModel: originalModel
                )
                AgentWorkspaceSection(agent: $agent)
                AgentCheckInsSection(agent: $agent)
                AgentConnectorsSection(
                    agent: $agent,
                    onConfigureDaytona: openDaytonaSettings
                )
                Section("Instructions") {
                    TextEditor(text: $agent.instructions)
                        .font(.body)
                        .frame(minHeight: 96)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            AgentEditorFooter(
                canSave: canSave,
                onDelete: deleteTeammate,
                onCancel: { dismiss() },
                onSave: saveTeammate
            )
        }
        .frame(width: 520, height: height)
        .sheetSurface()
        // A sheet sits outside the window's still faces; a form full of blinking ones kept it
        // drawing a fifth of a core while it stood open.
        .environment(\.avatarsStill, true)
    }
}

// MARK: - Actions

private extension AgentEditor {
    func deleteTeammate() {
        model.deleteAgent(agent.id)
        dismiss()
    }

    func saveTeammate() {
        model.updateAgent(agent)
        dismiss()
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

// MARK: - Sections

/// Live preview header: shows the teammate exactly as it will appear in the sidebar and chat header.
/// Clicking the avatar opens the full avatar customizer (Plush/Flat, shapes, eyes, colors, shuffle).
private struct AgentEditorHeader: View {
    @Binding var agent: Agent
    let providerName: String?
    @State private var showingCustomizer = false

    var body: some View {
        HStack(spacing: 12) {
            Button {
                showingCustomizer.toggle()
            } label: {
                AgentAvatar(agent: agent, size: 46)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "pencil")
                            .font(Theme.Glyph.editBadge)
                            .foregroundStyle(Theme.userText)
                            .frame(width: 18, height: 18)
                            .background(Theme.userBubble, in: Circle())
                            .overlay(Circle().strokeBorder(Theme.canvas, lineWidth: 1.5))
                    }
            }
            .buttonStyle(PressableStyle())
            .clickable()
            .help("Customize avatar style, shape, eyes, and color")
            .popover(isPresented: $showingCustomizer, arrowEdge: .bottom) {
                AvatarCustomizerPopover(agent: $agent)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(agent.name.isEmpty ? "Unnamed" : agent.name)
                    .font(Theme.title)
                    .foregroundStyle(Theme.text)
                // The role and the brain on one line, under the name, as the chat header reads.
                HStack(spacing: 6) {
                    Text(agent.role.isEmpty ? "No role yet" : agent.role)
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                    Text("·")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.tertiary)
                    ModelChip(model: agent.model, provider: providerName)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.top, 22)
        .padding(.bottom, 6)
    }
}

/// Name, role, tint swatches, and plush/flat character + eyes customizer.
private struct AgentIdentitySection: View {
    @Binding var agent: Agent
    @State private var showingCustomizer = false

    var body: some View {
        Section {
            TextField("Name", text: $agent.name)
            TextField("Role", text: $agent.role, prompt: Text("Inbox and invoices"))
            LabeledContent("Color") {
                TintPicker(selection: $agent.tint)
            }
            LabeledContent("Character") {
                LookPicker(agent: $agent)
            }
            LabeledContent("Style & Eyes") {
                HStack(spacing: 8) {
                    Text("\(agent.resolvedFinish.title) · \(agent.resolvedEyeStyle.title)")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                    Button("Customize…") { showingCustomizer.toggle() }
                        .popover(isPresented: $showingCustomizer, arrowEdge: .bottom) {
                            AvatarCustomizerPopover(agent: $agent)
                        }
                }
            }
        }
    }
}

/// Provider and model controls, local-brain access rule, and uncached token re-read warning.
private struct AgentBrainSection: View {
    @Environment(AppModel.self) private var model

    let originalProviderID: UUID
    let originalModel: String

    @Binding var agent: Agent

    private var brainChanged: Bool {
        agent.providerID != originalProviderID || agent.model != originalModel
    }

    private var brainImpact: BrainSwitchImpact {
        model.brainSwitchImpact(for: agent.id)
    }

    init(agent: Binding<Agent>, originalProviderID: UUID, originalModel: String) {
        self._agent = agent
        self.originalProviderID = originalProviderID
        self.originalModel = originalModel
    }

    var body: some View {
        let impact = brainImpact
        Section {
            Picker("Provider", selection: $agent.providerID) {
                ForEach(model.providers) { provider in
                    Text(provider.name).tag(provider.id)
                }
            }
            .onChange(of: agent.providerID) { oldValue, newValue in
                handleProviderChange(oldValue, newValue)
            }

            LabeledContent("Model") {
                ModelPickerButton(providerID: agent.providerID, selection: $agent.model)
            }

            if let brain = LocalBrain(providerID: agent.providerID), brain.personalUseOnly {
                BrainAccessNote(brain: brain)
            }

            // Highlight in amber as soon as the person picks a different brain on an active thread.
            if impact.isSignificant, brainChanged {
                BrainSwitchNotice(
                    impact: impact,
                    emphasized: true,
                    onCompact: impact.canCompact && !impact.isRoom ? { compactConversation() } : nil
                )
            }
        } header: {
            Text("Brain")
        } footer: {
            if impact.isSignificant, !brainChanged {
                let place = impact.isRoom ? "its active room" : "this conversation"
                let approx = UsageSettings.short(impact.tokens)
                Text("Switching brains drops prompt cache — a new model re-reads ~\(approx) tokens of \(place) uncached on its next reply. Compact first (0 tokens) to spend less.")
                    .formFooter()
            }
        }
    }
}

private extension AgentBrainSection {
    func handleProviderChange(_ oldValue: UUID, _ newValue: UUID) {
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

    func compactConversation() {
        model.compactNow(agent.id)
    }
}

/// Workspace fencing, web read trust, handoff hold, and project folder binding.
private struct AgentWorkspaceSection: View {
    @Binding var agent: Agent

    private var footerText: String {
        let commands = agent.fullAccess
            ? "Commands run without asking and can write anywhere on this Mac."
            : agent.projectURL == nil
                ? "Commands ask you first and cannot write outside the folder."
                : "Commands ask you first and cannot write outside it."
        let subject = agent.name.isEmpty ? "This teammate" : agent.name
        if let project = agent.projectURL {
            return "\(subject) reads and edits files in \(project.lastPathComponent) without asking. \(commands)"
        }
        return "\(subject) can read and write files in its own folder. Choose a project to have it work on your code instead. \(commands)"
    }

    var body: some View {
        Section {
            Toggle("Read web pages without asking", isOn: $agent.trustsWeb)
                .disabled(LocalBrain(providerID: agent.providerID)?.requiresFullAccess == true)
            Toggle("Wait for my OK before its work is passed on", isOn: $agent.holdsWork)
                .help("When another teammate hands it work, its answer waits in the chat until you pass it on.")
            LabeledContent("Folder") {
                HStack(spacing: 8) {
                    Text(agent.projectURL?.lastPathComponent ?? "Its own")
                        .foregroundStyle(Theme.secondary)
                        .help(agent.projectURL?.path ?? "")
                    Button(agent.projectURL == nil ? "Choose Project…" : "Change…", action: chooseProject)
                    if agent.projectURL != nil {
                        Button("Use Its Own", action: clearProject)
                    }
                }
            }
        } header: {
            Text("Workspace")
        } footer: {
            Text(footerText)
                .formFooter()
        }
    }
}

private extension AgentWorkspaceSection {
    func chooseProject() {
        if let folder = ProjectPicker.choose(for: agent) {
            agent.project = folder.resolvingSymlinksInPath().standardizedFileURL.path
        }
    }

    func clearProject() {
        agent.project = nil
    }
}

/// Periodic autonomous check-ins and quiet-hour bounds.
private struct AgentCheckInsSection: View {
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
        Section {
            Toggle("Check in on its own", isOn: heartbeatEnabled)
            if agent.heartbeat != nil {
                Picker("Every", selection: cadenceMinutes) {
                    ForEach([15, 30, 60, 120, 240, 480], id: \.self) { minutes in
                        Text(cadenceLabel(for: minutes)).tag(minutes)
                    }
                }
                LabeledContent("Quiet hours") {
                    HStack(spacing: 6) {
                        HourPicker(selection: hourBinding(\.quietFrom))
                        Text("to").foregroundStyle(Theme.secondary)
                        HourPicker(selection: hourBinding(\.quietUntil))
                    }
                }
            }
        } header: {
            Text("Check-ins")
        } footer: {
            Text("Every so often \(agent.name.isEmpty ? "it" : agent.name) looks at what it has open and writes only when there is something worth saying; otherwise the chat stays as it was. Each check-in is a call to its brain.")
                .formFooter()
        }
    }
}

private extension AgentCheckInsSection {
    func cadenceLabel(for minutes: Int) -> String {
        minutes < 60 ? "\(minutes) minutes" : minutes == 60 ? "1 hour" : "\(minutes / 60) hours"
    }

    func hourBinding(_ end: WritableKeyPath<Heartbeat, Int>) -> Binding<Int> {
        Binding(
            get: { agent.heartbeat?[keyPath: end] ?? 0 },
            set: { agent.heartbeat?[keyPath: end] = $0 }
        )
    }
}

/// One end of the quiet hours, as an hour of the day.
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

/// Daytona cloud computer toggle plus per-teammate MCP connector assignments.
private struct AgentConnectorsSection: View {
    @Environment(AppModel.self) private var model

    let onConfigureDaytona: () -> Void
    @Binding var agent: Agent

    private var namePossessive: String {
        agent.name.isEmpty ? "this teammate's" : "\(agent.name)'s"
    }

    init(agent: Binding<Agent>, onConfigureDaytona: @escaping () -> Void) {
        self._agent = agent
        self.onConfigureDaytona = onConfigureDaytona
    }

    var body: some View {
        Section {
            Toggle(isOn: $agent.daytonaEnabled) {
                HStack(spacing: 8) {
                    Image(systemName: "cloud")
                        .font(Theme.Glyph.panelRow)
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 18)
                    Text("Daytona cloud computer")
                        .font(Theme.rowTitle)
                        .foregroundStyle(Theme.text)
                }
            }

            if !model.offersTools(to: agent) {
                Text("This brain is chat-only. Daytona setup still asks for approval, but using the computer from chat needs a brain with Muster tools.")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !model.hasDaytonaAPIKey {
                Button("Configure Daytona in Settings", action: onConfigureDaytona)
                    .buttonStyle(.textLink)
            }

            if model.connectors.isEmpty {
                HStack {
                    Text("No connectors yet.")
                        .foregroundStyle(Theme.secondary)
                    Spacer()
                    SettingsLink { Text("Add in Settings") }
                }
            } else {
                ForEach(model.connectors) { connector in
                    ConnectorAssignment(
                        connector: connector,
                        isOn: connectorBinding(connector),
                        allowsReadOnly: readOnlyBinding(connector)
                    )
                }
            }
        } header: {
            Text("Connectors")
        } footer: {
            Text("Tools from these connectors appear in \(namePossessive) chats, and every write or send asks you first.")
                .formFooter()
        }
    }
}

private extension AgentConnectorsSection {
    /// Whether this teammate may use the connector; switching it off also drops read-only trust.
    func connectorBinding(_ connector: Connector) -> Binding<Bool> {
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

    /// The read-only trust for one connector; only meaningful while the connector is on.
    func readOnlyBinding(_ connector: Connector) -> Binding<Bool> {
        Binding(
            get: { agent.connectors.first { $0.connectorID == connector.id }?.allowsReadOnly ?? false },
            set: { allowsReadOnly in
                guard let index = agent.connectors.firstIndex(where: { $0.connectorID == connector.id }) else { return }
                agent.connectors[index].allowsReadOnly = allowsReadOnly
            }
        )
    }
}

/// Bottom action strip: Delete, Cancel, and Save.
private struct AgentEditorFooter: View {
    let canSave: Bool
    let onDelete: () -> Void
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button("Delete Teammate", role: .destructive, action: onDelete)
                .buttonStyle(SecondaryButtonStyle())
            Spacer()
            Button("Cancel", role: .cancel, action: onCancel)
                .buttonStyle(SecondaryButtonStyle())
                .keyboardShortcut(.cancelAction)
            Button("Save", action: onSave)
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
        }
        .padding(16)
    }
}

// MARK: - Pickers & Connector Row

/// One connector in the editor. Both toggles share a fixed-height row, so switching a connector
/// on or off never moves the rows below it.
private struct ConnectorAssignment: View {
    let connector: Connector
    @Binding var isOn: Bool
    @Binding var allowsReadOnly: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                ConnectorIcon(connector: connector, size: 18)
                Text(connector.name)
                    .font(Theme.rowTitle)
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 8)
                Toggle(connector.name, isOn: $isOn)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            HStack(spacing: 8) {
                Text("Allow read-only tools without asking")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .padding(.leading, 26)
                    .accessibilityHidden(true)
                Spacer(minLength: 8)
                Toggle("Allow read-only tools without asking", isOn: $allowsReadOnly)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .padding(.trailing, 4)
                    .accessibilityLabel("Allow read-only tools without asking for \(connector.name)")
            }
            // Always there, dimmed until the connector is on: no hole under a connector that is off.
            .opacity(isOn ? 1 : 0.4)
            .disabled(!isOn)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 3)
        .animation(Theme.quick, value: isOn)
    }
}

/// Two rows of six curated tints; the chosen one gets a concentric ring with a gap.
private struct TintPicker: View {
    private static let columns = Array(repeating: GridItem(.fixed(24), spacing: 6), count: 6)
    @Binding var selection: Tint

    var body: some View {
        LazyVGrid(columns: Self.columns, spacing: 4) {
            ForEach(Tint.allCases, id: \.self) { tint in
                TintSwatchButton(tint: tint, isSelected: selection == tint) {
                    selection = tint
                }
            }
        }
        .fixedSize()
        .animation(Theme.quick, value: selection)
    }
}

private struct TintSwatchButton: View {
    let tint: Tint
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(Theme.tint(tint))
                .frame(width: 14, height: 14)
                .padding(3)
                .overlay(
                    Circle()
                        .strokeBorder(Theme.tint(tint).opacity(isSelected ? 1 : hovering ? 0.45 : 0), lineWidth: 1.5)
                )
                .frame(width: 24, height: 22)
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help(tint.rawValue.capitalized)
        .accessibilityLabel(tint.rawValue.capitalized)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Two rows of six plush silhouettes in the teammate's color, plus custom SVG/JSON import.
/// Uses a fixed preview ID so every tile hits `FurCache` and `FacePictures.stillFace` without churn.
private struct LookPicker: View {
    private static let previewID = UUID(uuidString: "00000000-0000-4000-8000-000000000101")!
    private static let columns = Array(repeating: GridItem(.fixed(30), spacing: 4), count: 6)

    @Binding var agent: Agent
    @State private var hoveringAdd = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            LazyVGrid(columns: Self.columns, spacing: 4) {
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
            .fixedSize()

            HStack(spacing: 6) {
                // An imported shape sits below the built-in grid while the teammate wears it.
                if let custom = agent.customLook {
                    LookTileButton(
                        preview: previewAgent(look: agent.look, custom: custom),
                        selected: true,
                        label: custom.name
                    ) {}
                    .help("\(custom.name), imported")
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
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                            .font(Theme.Glyph.smallButton)
                        Text("Import…")
                            .font(Theme.smallDetail)
                    }
                    .foregroundStyle(hoveringAdd ? Theme.text : Theme.secondary)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(hoveringAdd ? Theme.hover : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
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
            avatarFinish: agent.resolvedFinish, customLook: custom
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
            AgentAvatar(agent: preview, size: 22, gaze: .zero)
                .padding(4)
                .background(
                    selected ? Theme.selected : hovering ? Theme.hover : Color.clear,
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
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
