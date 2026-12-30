import MusterCore
import SwiftUI

/// Ready-made startup, engineering, creative/video, and code-review crews plus a Custom Crew builder.
struct CrewPacksSection: View {
    let onAddCrew: (CrewTemplate) -> Void
    let onBuildCustom: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Crews")
                        .font(Theme.title)
                        .foregroundStyle(Theme.text)
                    Text("Several teammates and a room they share.")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 12)
                Button(action: onBuildCustom) {
                    Text("New Crew…")
                }
                .buttonStyle(SecondaryButtonStyle())
            }
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: 2),
                alignment: .leading, spacing: 14
            ) {
                ForEach(CrewCatalog.templates) { crew in
                    CrewPackCard(crew: crew) { onAddCrew(crew) }
                }
            }
            .environment(\.avatarsStill, true)
        }
    }
}

private struct CrewPackCard: View {
    let crew: CrewTemplate
    let previewAgents: [Agent]
    let onCreate: () -> Void

    init(crew: CrewTemplate, onCreate: @escaping () -> Void) {
        self.crew = crew
        self.previewAgents = TeammatePreviewID.crewAgents(for: crew)
        self.onCreate = onCreate
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                HStack(spacing: -8) {
                    ForEach(previewAgents) { agent in
                        AgentAvatar(agent: agent, size: 30, gaze: .zero)
                    }
                }
                Spacer(minLength: 8)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(crew.name)
                    .font(Theme.bodyEmphasis)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text(crew.summary)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            HStack {
                Text("\(crew.memberCount) teammates · \(crew.roomName) room")
                    .font(Theme.chip)
                    .foregroundStyle(Theme.tertiary)
                Spacer()
                Button(action: onCreate) { PillLabel(text: "Add") }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel("Add the \(crew.name) crew")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 152, alignment: .topLeading)
        // The same ground as the teammates' cards below. Only Add does something, so the card stays still.
        .background(Theme.raised.opacity(0.5), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// Interactive sheet that lets the person assemble any custom crew from `TeammateCatalog` into one Room.
struct CustomCrewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onCreate: (String, [String]) -> Void

    @State private var roomName = "My Crew"
    @State private var search = ""
    @State private var picked: [String] = []

    private var filtered: [TeammateTemplate] {
        TeammateCatalog.search(search)
    }

    private var selectedTemplates: [TeammateTemplate] {
        picked.compactMap(TeammateCatalog.template(id:))
    }

    private var uniqueSkillCount: Int {
        Set(selectedTemplates.flatMap(\.skills)).count
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("New crew")
                            .font(Theme.title)
                            .foregroundStyle(Theme.text)
                        Text("Pick the teammates. They get a room of their own.")
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.secondary)
                    }
                    Spacer()
                    if !selectedTemplates.isEmpty {
                        HStack(spacing: -8) {
                            ForEach(selectedTemplates.prefix(6)) { template in
                                AgentAvatar(agent: TeammatePreviewID.agent(for: template), size: 28, gaze: .zero)
                            }
                        }
                    }
                }

                HStack(spacing: 10) {
                    TextField("Name", text: $roomName)
                        .textFieldStyle(.roundedBorder)
                    TextField("Search teammates", text: $search)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 200)
                }

                HStack(spacing: 6) {
                    Text("Start from")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.tertiary)
                    quickPreset("Startup HQ", ids: ["cto-architect", "cmo-growth", "code-builder", "devops-cicd", "canva-designer"])
                    quickPreset("Dev & CI/CD", ids: ["cto-architect", "fullstack-shipper", "devops-cicd", "code-reviewer"])
                    quickPreset("Video & Canva", ids: ["cmo-growth", "video-director", "canva-designer", "storyboard-lab", "ad-reel-studio"])
                }
            }
            .padding(18)

            Rectangle().fill(Theme.hairline).frame(height: 1)

            ScrollView {
                let pickedSet = Set(picked)
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(filtered) { template in
                        CustomCrewPickerRow(
                            template: template,
                            selected: pickedSet.contains(template.id)
                        ) {
                            toggle(template.id)
                        }
                        .equatable()
                    }
                }
                .padding(16)
            }

            Rectangle().fill(Theme.hairline).frame(height: 1)

            HStack {
                Text(selectionSummary)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .monospacedDigit()
                Spacer()
                Button("Cancel", role: .cancel, action: close)
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button("Create Crew", action: createCrew)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(picked.isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 600, height: 560)
        .sheetSurface()
        .environment(\.avatarsStill, true)
    }

    private var selectionSummary: String {
        guard !picked.isEmpty else { return "Pick at least one teammate" }
        let skills = uniqueSkillCount
        return skills > 0 ? "\(picked.count) selected · \(skills) starter skills" : "\(picked.count) selected"
    }

    private func toggle(_ id: String) {
        if let index = picked.firstIndex(of: id) {
            picked.remove(at: index)
        } else {
            picked.append(id)
        }
    }

    private func quickPreset(_ label: String, ids: [String]) -> some View {
        Button(label) { applyPreset(label, ids: ids) }
            .buttonStyle(.pill)
            .clickable()
    }

    private func applyPreset(_ label: String, ids: [String]) {
        roomName = label
        picked = ids
    }

    private func createCrew() {
        onCreate(roomName, picked)
        dismiss()
    }

    private func close() {
        dismiss()
    }
}

/// Equatable picker row so toggling one teammate never redraws the rest of the catalog.
private struct CustomCrewPickerRow: View, Equatable {
    let template: TeammateTemplate
    let selected: Bool
    let onToggle: () -> Void

    nonisolated static func == (lhs: CustomCrewPickerRow, rhs: CustomCrewPickerRow) -> Bool {
        lhs.template.id == rhs.template.id && lhs.selected == rhs.selected
    }

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Theme.tint(template.tint) : Theme.tertiary)
                    .font(Theme.body)
                AgentAvatar(agent: TeammatePreviewID.agent(for: template), size: 24, gaze: .zero)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(template.name)
                            .font(Theme.rowTitle)
                            .foregroundStyle(Theme.text)
                        Text(template.category)
                            .font(Theme.tag)
                            .foregroundStyle(Theme.secondary)
                            .padding(.horizontal, 6)
                            .frame(height: 16)
                            .background(Theme.canvas, in: Capsule())
                    }
                    Text(template.role)
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(selected ? Theme.selected : Theme.raised.opacity(0.45), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .clickable()
    }
}

/// Stable placeholder IDs and cached preview `Agent`s so cards, hover states and sheets never
/// allocate fresh UUIDs or rebuild avatar models on redraw.
enum TeammatePreviewID {
    static let provider = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    private static let cachedAgents: [String: Agent] = Dictionary(
        uniqueKeysWithValues: TeammateCatalog.templates.map { template in
            (
                template.id,
                Agent(
                    id: id(for: template.id),
                    name: template.name,
                    role: template.role,
                    providerID: provider,
                    model: "",
                    tint: template.tint,
                    look: template.look
                )
            )
        }
    )

    private static let cachedCrews: [String: [Agent]] = Dictionary(
        uniqueKeysWithValues: CrewCatalog.templates.map { crew in
            if crew.id == "code-review" {
                return (
                    crew.id,
                    [
                        Agent(id: id(for: "crew-arch"), name: "Architect", providerID: provider, model: "", tint: .sky, look: .bloom),
                        Agent(id: id(for: "crew-rev"), name: "Reviewer", providerID: provider, model: "", tint: .sage, look: .pebble),
                        Agent(id: id(for: "crew-sec"), name: "Security", providerID: provider, model: "", tint: .coral, look: .star),
                    ]
                )
            }
            return (crew.id, crew.resolvedTeammates.prefix(5).map { agent(for: $0) })
        }
    )

    static func agent(for template: TeammateTemplate) -> Agent {
        cachedAgents[template.id] ?? Agent(
            id: id(for: template.id),
            name: template.name,
            role: template.role,
            providerID: provider,
            model: "",
            tint: template.tint,
            look: template.look
        )
    }

    static func crewAgents(for crew: CrewTemplate) -> [Agent] {
        cachedCrews[crew.id] ?? crew.resolvedTeammates.prefix(5).map { agent(for: $0) }
    }

    static func id(for templateID: String) -> UUID {
        var bytes = [UInt8](repeating: 0, count: 16)
        for (index, byte) in templateID.utf8.enumerated() {
            bytes[index % 16] ^= byte &+ UInt8(truncatingIfNeeded: index &* 31)
        }
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}
