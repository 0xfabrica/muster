import MusterCore
import SwiftUI

struct TeammatesPane: View {
    @Environment(AppModel.self) private var model
    let query: String
    @Binding var open: TeammateTemplate.ID?
    let onAdded: () -> Void
    /// The category chip picked above the grid; nil shows every section.
    @State private var category: String?

    var body: some View {
        if let id = open, let template = TeammateCatalog.template(id: id) {
            TemplateDetail(template: template, onBack: { open = nil }, onAdd: { add(template) })
        } else {
            grid
        }
    }

    private var grid: some View {
        let templates = TeammateCatalog.search(query)
        let categories = TeammateCatalog.categories.filter { name in templates.contains { $0.category == name } }
        let visibleCategories = categories.filter { category == nil || $0 == category }
        return TileGrid {
            if categories.count > 1 {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        CategoryChip(title: "All", isOn: category == nil) { category = nil }
                        ForEach(categories, id: \.self) { name in
                            CategoryChip(title: name, isOn: category == name) { category = category == name ? nil : name }
                        }
                    }
                }
                .scrollIndicators(.never)
            }
            // A few to start with, before the sections; only while browsing everything.
            if query.trimmingCharacters(in: .whitespaces).isEmpty, category == nil {
                CodeReviewCrewBanner {
                    model.createCodeReviewCrew()
                    onAdded()
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text("Start here")
                        .font(Theme.title)
                        .foregroundStyle(Theme.text)
                    HStack(alignment: .top, spacing: 16) {
                        ForEach(TeammateCatalog.featured.compactMap { id in templates.first { $0.id == id } }) { template in
                            FeaturedCard(template: template, onOpen: { open = template.id }) { add(template) }
                        }
                    }
                }
            }
            ForEach(visibleCategories, id: \.self) { name in
                let sectionTemplates = templates.filter { $0.category == name }
                VStack(alignment: .leading, spacing: 10) {
                    Text(name)
                        .font(Theme.title)
                        .foregroundStyle(Theme.text)
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top), count: 3),
                        alignment: .leading, spacing: 16
                    ) {
                        ForEach(sectionTemplates) { template in
                            TemplateCard(template: template, onOpen: { open = template.id }) { add(template) }
                        }
                    }
                }
            }

            if templates.isEmpty {
                Text("No teammate matches “\(query)”. Start one from scratch with the + in the sidebar.")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.tertiary)
            }

            GridSection("From elsewhere") {
                ImportTile { TeammateSharing.importTeammates(into: model) }
            }
        }
        .onChange(of: query) { category = nil }
    }

    private func add(_ template: TeammateTemplate) {
        model.addAgent(from: template)
        onAdded()
    }
}

/// One-click starter pack that spins up a 3-model Code Review Room (Architect, Reviewer, Security).
private struct CodeReviewCrewBanner: View {
    let onCreate: () -> Void
    @State private var hovering = false

    private var previewAgents: [Agent] {
        [
            Agent(id: TeammatePreviewID.id(for: "crew-arch"), name: "Architect", providerID: TeammatePreviewID.provider, model: "", tint: .sky, look: .bloom),
            Agent(id: TeammatePreviewID.id(for: "crew-rev"), name: "Reviewer", providerID: TeammatePreviewID.provider, model: "", tint: .sage, look: .pebble),
            Agent(id: TeammatePreviewID.id(for: "crew-sec"), name: "Security", providerID: TeammatePreviewID.provider, model: "", tint: .coral, look: .star),
        ]
    }

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: -8) {
                ForEach(previewAgents) { agent in
                    AgentAvatar(agent: agent, size: 34, gaze: .zero)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Code Review Crew")
                        .font(Theme.bodyEmphasis)
                        .foregroundStyle(Theme.text)
                    Text("3 teammates + Room")
                        .font(Theme.tag)
                        .foregroundStyle(Theme.secondary)
                        .padding(.horizontal, 6)
                        .frame(height: 17)
                        .background(Theme.canvas, in: Capsule())
                }
                Text("Architect, Reviewer, and Security in one Room. Pick any project folder for parallel multi-model PR reviews.")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 12)
            Button("Create Code Room", action: onCreate)
                .buttonStyle(PrimaryButtonStyle())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(hovering ? Theme.hover : Theme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
    }
}

/// Stable placeholder IDs so template cards do not rebuild avatars with fresh UUIDs on every redraw.
private enum TeammatePreviewID {
    static let provider = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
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

/// A filter above the teammates grid.
private struct CategoryChip: View {
    let title: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.control)
                .foregroundStyle(isOn ? Theme.text : Theme.secondary)
                .padding(.horizontal, 12)
                .frame(minHeight: 28)
                .background(isOn ? Theme.selected : .clear, in: Capsule())
                .overlay(Capsule().strokeBorder(isOn ? .clear : Theme.hairlineStrong, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Everything a ready-made teammate comes with, before it joins the crew or teaches one in it.
private struct TemplateDetail: View {
    @Environment(AppModel.self) private var model
    let template: TeammateTemplate
    let onBack: () -> Void
    let onAdd: () -> Void
    /// What the last Teach gave, said under the buttons; the same height when empty.
    @State private var taughtNote = ""

    private var preview: Agent {
        Agent(
            id: TeammatePreviewID.id(for: template.id),
            name: template.name, role: template.role,
            providerID: TeammatePreviewID.provider, model: "", tint: template.tint, look: template.look
        )
    }


    private func teach(_ agent: Agent) {
        let taught = model.teach(template, to: agent.id)
        guard !taught.isEmpty else {
            taughtNote = "\(agent.name) already knows this."
            return
        }
        var parts: [String] = []
        if taught.instructions { parts.append("its instructions") }
        if taught.connectors > 0 { parts.append(taught.connectors == 1 ? "1 connector" : "\(taught.connectors) connectors") }
        if taught.routines > 0 { parts.append(taught.routines == 1 ? "1 routine, paused" : "\(taught.routines) routines, paused") }
        taughtNote = "\(agent.name) now has " + ListFormatter.localizedString(byJoining: parts) + "."
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Button(action: onBack) {
                    Label("Teammates", systemImage: "chevron.left")
                        .font(Theme.backLink)
                        .foregroundStyle(Theme.secondary)
                }
                .buttonStyle(PressableStyle())
                .keyboardShortcut(.leftArrow, modifiers: .command)

                HStack(alignment: .center, spacing: 16) {
                    AgentAvatar(agent: preview, size: 72, gaze: CGPoint(x: 0.3, y: -0.2))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(template.name)
                            .font(Theme.display)
                            .foregroundStyle(Theme.text)
                        Text("\(template.role) · \(template.category)")
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.secondary)
                    }
                    Spacer(minLength: 16)
                    VStack(alignment: .trailing, spacing: 6) {
                        HStack(spacing: 8) {
                            if !model.agents.isEmpty {
                                Menu {
                                    Section("Give what \(template.name) knows to") {
                                        ForEach(model.agents) { agent in
                                            Button(agent.name) { teach(agent) }
                                        }
                                    }
                                } label: {
                                    Label("Teach to…", systemImage: "sparkles")
                                }
                                .menuStyle(.button)
                                .buttonStyle(SecondaryButtonStyle())
                                .menuIndicator(.hidden)
                                .fixedSize()
                                .help("Give a teammate you have this one's instructions, connectors and routines")
                            }
                            Button("Add to Crew", action: onAdd)
                                .buttonStyle(PrimaryButtonStyle())
                                .keyboardShortcut(.defaultAction)
                        }
                        Text(taughtNote.isEmpty ? " " : taughtNote)
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.tint(.sage))
                            .lineLimit(1)
                    }
                }

                Text(template.summary)
                    .font(Theme.body)
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)

                DetailSection("Instructions") {
                    Text(template.instructions)
                        .font(Theme.body)
                        .foregroundStyle(Theme.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                DetailSection("Routines") {
                    if template.routines.isEmpty {
                        DetailNote("None to start with. Ask it in the chat to repeat something and it sets one up.")
                    } else {
                        ForEach(template.routines, id: \.title) { routine in
                            DetailRow(symbol: "clock", title: routine.title, detail: "\(routine.schedule.summary) · \(routine.instructions)")
                        }
                        DetailNote("Added paused, since routines spend your key. Switch them on from its panel.")
                    }
                }

                DetailSection("Connectors") {
                    let connectors = template.connectors.compactMap(ConnectorCatalog.template(id:))
                    if connectors.isEmpty {
                        DetailNote("None. It works with its own folder and the web.")
                    } else {
                        ForEach(connectors) { connector in
                            let added = model.connectors.contains { $0.templateID == connector.id }
                            HStack(spacing: 12) {
                                ConnectorIcon(template: connector, size: 28)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(connector.name)
                                        .font(Theme.rowTitle)
                                        .foregroundStyle(Theme.text)
                                    Text(added ? "In your crew: switched on for it" : "Not added yet: add it from Connectors")
                                        .font(Theme.rowDetail)
                                        .foregroundStyle(Theme.secondary)
                                }
                            }
                        }
                    }
                }

                DetailSection("Memory") {
                    DetailNote("Starts empty and keeps what you tell it: your preferences, decisions and corrections.")
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 14)
            .padding(.bottom, 28)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
    }
}

private struct DetailSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(Theme.title)
                .foregroundStyle(Theme.text)
            content
        }
    }
}

private struct DetailRow: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol)
                .font(Theme.Glyph.libraryRow)
                .foregroundStyle(Theme.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(Theme.rowTitle)
                    .foregroundStyle(Theme.text)
                Text(detail)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct DetailNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(Theme.rowDetail)
            .foregroundStyle(Theme.tertiary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// What a ready-made teammate brings: "2 apps · 1 routine".
private func brings(_ template: TeammateTemplate) -> String {
    var parts: [String] = []
    let apps = template.connectors.count
    if apps > 0 { parts.append(apps == 1 ? "1 app" : "\(apps) apps") }
    let routines = template.routines.count
    if routines > 0 { parts.append(routines == 1 ? "1 routine" : "\(routines) routines") }
    return parts.isEmpty ? "Ready as it is" : parts.joined(separator: " · ")
}

/// A larger card for the teammates the library suggests first: the character big, a wash of its
/// color behind it, the job in a line, and what it brings.
private struct FeaturedCard: View {
    let template: TeammateTemplate
    let onOpen: () -> Void
    let onAdd: () -> Void
    @State private var hovering = false

    private var preview: Agent {
        Agent(
            id: TeammatePreviewID.id(for: template.id),
            name: template.name, role: template.role,
            providerID: TeammatePreviewID.provider, model: "", tint: template.tint, look: template.look
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Theme.tint(template.tint).opacity(0.14))
                AgentAvatar(agent: preview, size: 76)
            }
            .frame(height: 112)
            .gazeBlock()

            VStack(alignment: .leading, spacing: 3) {
                Text(template.name)
                    .font(Theme.bodyEmphasis)
                    .foregroundStyle(Theme.text)
                Text(template.role)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
            }
            HStack {
                Text(brings(template))
                    .font(Theme.chip)
                    .foregroundStyle(Theme.tertiary)
                Spacer()
                Button(action: onAdd) { PillLabel(text: "Add") }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel("Add \(template.name) to the crew")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(hovering ? Theme.hover : Theme.raised.opacity(0.5))
        )
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onTapGesture(perform: onOpen)
        .clickable()
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .accessibilityAction(named: "Show details", onOpen)
        .gazeBlock()
    }
}

/// A ready-made teammate: its character, its job, and the apps it works with.
private struct TemplateCard: View {
    let template: TeammateTemplate
    let onOpen: () -> Void
    let onAdd: () -> Void
    @State private var hovering = false

    /// Drawn like the real thing, so what you add is what you see.
    private var preview: Agent {
        Agent(
            id: TeammatePreviewID.id(for: template.id),
            name: template.name, role: template.role,
            providerID: TeammatePreviewID.provider, model: "", tint: template.tint, look: template.look
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                AgentAvatar(agent: preview, size: 52)
                Spacer()
                HStack(spacing: 4) {
                    ForEach(template.connectors.compactMap(ConnectorCatalog.template(id:))) { connector in
                        ConnectorIcon(template: connector, size: 24)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(template.name)
                    .font(Theme.bodyEmphasis)
                    .foregroundStyle(Theme.text)
                Text(template.summary)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(3, reservesSpace: true)
            }
            HStack {
                // The section already names the category; the footer says what it repeats.
                if let routine = template.routines.first {
                    Label(routine.schedule.summary, systemImage: "clock")
                        .font(Theme.chip)
                        .foregroundStyle(Theme.tertiary)
                        .lineLimit(1)
                        .help("Comes with the routine “\(routine.title)”, paused until you switch it on.")
                } else {
                    Text(brings(template))
                        .font(Theme.chip)
                        .foregroundStyle(Theme.tertiary)
                }
                Spacer()
                Button(action: onAdd) { PillLabel(text: "Add") }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel("Add \(template.name) to the crew")
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(hovering ? Theme.hover : Theme.raised.opacity(0.5))
        )
        // The card opens the detail; the Add pill inside it still adds right away.
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onTapGesture(perform: onOpen)
        .clickable()
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .accessibilityAction(named: "Show details", onOpen)
        .gazeBlock()
    }
}
