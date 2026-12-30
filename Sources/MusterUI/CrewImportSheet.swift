import MusterCore
import SwiftUI

/// Import Teammates, in one sheet: what Muster can read and where to drop it, then who is in there
/// (ADR 0048). Both steps share a size, so going on or back moves nothing.
public struct CrewImportSheet: View {
    @State private var preview: CrewPreview?

    public init(preview: CrewPreview? = nil) {
        _preview = State(initialValue: preview)
    }

    public var body: some View {
        Group {
            if let preview {
                CrewPreviewStep(preview: preview) { self.preview = nil }
            } else {
                CrewSourceStep { preview = $0 }
            }
        }
        .frame(width: 560, height: 600)
        .sheetSurface()
        .environment(\.avatarsStill, true)
    }
}

/// The title, one line under it, and the way out: the same on both steps.
private struct ImportHeader: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.title)
                    .foregroundStyle(Theme.text)
                Text(detail)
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
    }
}

/// Where the teammates come from: a place to drop them and the formats Muster reads.
private struct CrewSourceStep: View {
    @Environment(AppModel.self) private var model
    let onRead: (CrewPreview) -> Void
    @State private var dropping = false
    @State private var problem: String?

    private static let example = """
    ---
    name: code-reviewer
    description: Reviews changes for bugs.
    ---
    Read the diff. Point at the line and say why.
    """

    var body: some View {
        VStack(spacing: 0) {
            ImportHeader(title: "Import teammates", detail: "From another Mac, or from a tool that keeps agents as files.")

            VStack(alignment: .leading, spacing: 18) {
                dropArea

                VStack(alignment: .leading, spacing: 8) {
                    Text("What you can import")
                        .font(Theme.control)
                        .foregroundStyle(Theme.secondary)
                    VStack(spacing: 0) {
                        FormatRow(symbol: "person.2", title: "Crew", tag: ".\(CrewFile.fileExtension)",
                                  detail: "From Export Crew… in the File menu, with its rooms.")
                        SettingsHairline()
                        FormatRow(symbol: "person", title: "Teammate", tag: ".\(TeammateFile.fileExtension)",
                                  detail: "From Export Teammate… in its chat.")
                        SettingsHairline()
                        FormatRow(symbol: "folder", title: "Folder or project", tag: "",
                                  detail: "Its Markdown agents, also those in .claude/agents.")
                        SettingsHairline()
                        FormatRow(symbol: "doc.text", title: "Markdown agent", tag: ".md",
                                  detail: "A name and description on top, instructions below:")
                        Text(Self.example)
                            .font(Theme.codeSmall)
                            .foregroundStyle(Theme.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .padding(.leading, 46)
                            .padding(.trailing, 14)
                            .padding(.bottom, 12)
                    }
                    .settingsCard()
                }
            }
            .padding(.horizontal, 22)

            Spacer(minLength: 0)
            // Two lines are kept for a problem, so nothing moves when one shows up.
            Text(problem ?? "You see who is inside and choose who joins before anything is added.")
                .font(Theme.rowDetail)
                .foregroundStyle(problem == nil ? Theme.tertiary : Theme.danger)
                .lineLimit(2, reservesSpace: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22)
                .padding(.bottom, 14)
        }
        .contentShape(Rectangle())
        .dropDestination(for: URL.self) { items, _ in
            guard items.count == 1, let url = items.first else {
                problem = "Drop one at a time, or the folder they are all in."
                return false
            }
            return read(url)
        } isTargeted: { dropping = $0 }
    }

    private var dropArea: some View {
        VStack(spacing: 10) {
            Text(dropping ? "Drop to look inside" : "Drop a file or folder here")
                .font(Theme.rowTitle)
                .foregroundStyle(Theme.text)
            Button("Choose…") {
                if let url = TeammateSharing.chooseImport() { read(url) }
            }
            .buttonStyle(PrimaryButtonStyle())
            .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 112)
        .background {
            RoundedRectangle(cornerRadius: Theme.settingsRadius, style: .continuous)
                .fill(Color.accentColor.opacity(dropping ? 0.06 : 0))
                .strokeBorder(
                    dropping ? Color.accentColor.opacity(0.55) : Theme.hairlineStrong,
                    style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])
                )
        }
        .animation(Theme.quick, value: dropping)
    }

    @discardableResult
    private func read(_ url: URL) -> Bool {
        do {
            onRead(try model.previewCrew(at: url))
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }
}

/// One thing Muster reads: what it is, its file ending, and where it comes from.
private struct FormatRow: View {
    let symbol: String
    let title: String
    let tag: String
    let detail: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(Theme.Glyph.libraryRow)
                .foregroundStyle(Theme.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.rowTitle).foregroundStyle(Theme.text)
                Text(detail).font(Theme.rowDetail).foregroundStyle(Theme.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(tag).font(Theme.codeSmall).foregroundStyle(Theme.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }
}

/// What an import would bring, before anything changes: each teammate to tick or leave, the name
/// it takes here, what comes with it and what this Mac still lacks for it.
private struct CrewPreviewStep: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let preview: CrewPreview
    let onBack: () -> Void
    @State private var picked: Set<Int>
    @State private var problem: String?

    init(preview: CrewPreview, onBack: @escaping () -> Void) {
        self.preview = preview
        self.onBack = onBack
        _picked = State(initialValue: Set(preview.items.map(\.id)))
    }

    var body: some View {
        VStack(spacing: 0) {
            ImportHeader(
                title: preview.items.count == 1 ? "Bring in a teammate" : "Bring in \(preview.items.count) teammates",
                detail: "\(preview.source). Nothing changes until you add them."
            )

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
                Button("Back", action: onBack)
                    .buttonStyle(SecondaryButtonStyle())
                Button(picked.count == 1 ? "Add 1" : "Add \(picked.count)") { add() }
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(picked.isEmpty)
            }
            .padding(16)
        }
    }

    private var roomsLine: String {
        let names = preview.rooms.map(\.name).inWords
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
        if !item.missingConnectors.isEmpty { parts.append("needs \(item.missingConnectors.inWords)") }
        return parts.joined(separator: " · ")
    }
}
