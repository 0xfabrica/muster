import MusterCore
import SwiftUI

/// What an import would bring, before anything changes: each teammate to tick or leave, the name
/// it takes here, what comes with it and what this Mac still lacks for it (ADR 0048).
public struct CrewImportSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let preview: CrewPreview
    @State private var picked: Set<Int>
    @State private var problem: String?

    public init(preview: CrewPreview) {
        self.preview = preview
        _picked = State(initialValue: Set(preview.items.map(\.id)))
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(preview.items.count == 1 ? "Bring in a teammate" : "Bring in \(preview.items.count) teammates")
                        .font(Theme.title)
                        .foregroundStyle(Theme.text)
                    Text("\(preview.source). Nothing changes until you add them.")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                }
                Spacer()
                ChromeButton(symbol: "xmark", help: "Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 22)
            .padding(.top, 20)
            .padding(.bottom, 14)

            ScrollView {
                VStack(spacing: 0) {
                    ForEach(preview.items) { item in
                        if item.id != preview.items.first?.id { SettingsHairline() }
                        Row(item: item, isOn: Binding(
                            get: { picked.contains(item.id) },
                            set: { if $0 { picked.insert(item.id) } else { picked.remove(item.id) } }
                        ))
                    }
                }
                .settingsCard()
                .padding(.horizontal, 22)
                if !preview.rooms.isEmpty {
                    Text(roomsLine)
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 24)
                        .padding(.top, 10)
                }
            }

            HStack(spacing: 10) {
                Text(problem ?? "Routines arrive paused. Brains pick what this Mac has keys for.")
                    .font(Theme.rowDetail)
                    .foregroundStyle(problem == nil ? Theme.tertiary : Theme.danger)
                    .lineLimit(2)
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(SecondaryButtonStyle())
                Button(picked.count == 1 ? "Add 1" : "Add \(picked.count)") { add() }
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(picked.isEmpty)
            }
            .padding(16)
        }
        .frame(width: 560, height: min(620, 210 + CGFloat(preview.items.count) * 66))
        .sheetSurface()
        .environment(\.avatarsStill, true)
    }

    private var roomsLine: String {
        let names = preview.rooms.map(\.name).formatted(.list(type: .and))
        return "\(preview.rooms.count == 1 ? "The room" : "The rooms") \(names) \(preview.rooms.count == 1 ? "comes" : "come") along when everyone in \(preview.rooms.count == 1 ? "it" : "them") does."
    }

    private func add() {
        do {
            try model.importCrew(preview, picked: picked)
            dismiss()
        } catch {
            problem = error.localizedDescription
        }
    }
}

private struct Row: View {
    @Environment(AppModel.self) private var model
    let item: CrewPreview.Item
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 12) {
            Toggle("", isOn: $isOn)
                .toggleStyle(.checkbox)
                .labelsHidden()
            AgentAvatar(agent: face, size: 32)
                .opacity(isOn ? 1 : 0.45)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.name).font(Theme.rowTitle).foregroundStyle(Theme.text)
                    if item.name != item.teammate.name {
                        Text("you have a \(item.teammate.name)").font(Theme.meta).foregroundStyle(Theme.tertiary)
                    }
                }
                Text(detail)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture { isOn.toggle() }
        .clickable()
    }

    /// The face it will have, drawn before it exists.
    private var face: Agent {
        Agent(name: item.teammate.name, providerID: UUID(), model: "", tint: item.teammate.tint,
              look: item.teammate.look, customLook: item.teammate.customLook)
    }

    private var detail: String {
        let teammate = item.teammate
        var parts = [teammate.role.isEmpty ? "No role yet" : teammate.role]
        if !teammate.skills.isEmpty { parts.append(teammate.skills.count == 1 ? "1 skill" : "\(teammate.skills.count) skills") }
        if !teammate.routines.isEmpty { parts.append(teammate.routines.count == 1 ? "1 routine" : "\(teammate.routines.count) routines") }
        if !item.missingConnectors.isEmpty { parts.append("needs \(item.missingConnectors.formatted(.list(type: .and)))") }
        return parts.joined(separator: " · ")
    }
}
