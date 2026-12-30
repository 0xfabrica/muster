import MusterCore
import SwiftUI

struct TeammatesPane: View {
    @Environment(AppModel.self) private var model
    let query: String
    @Binding var open: TeammateTemplate.ID?
    let onAdded: () -> Void
    /// The category chip picked above the grid; nil shows Featured and every section.
    @State private var category: String?
    @State private var expandedCategories: Set<String> = []
    @State private var buildingCrew = false

    var body: some View {
        Group {
            if let id = open, let template = TeammateCatalog.template(id: id) {
                TemplateDetail(template: template, onBack: { open = nil }, onAdd: { add(template) })
            } else {
                grid
            }
        }
        .sheet(isPresented: $buildingCrew) {
            CustomCrewSheet { name, ids in
                model.addCustomCrew(name: name, templateIDs: ids)
                onAdded()
            }
        }
    }

    private var grid: some View {
        let templates = TeammateCatalog.search(query)
        let categories = TeammateCatalog.categories.filter { name in templates.contains { $0.category == name } }
        let isBrowsingAll = query.trimmingCharacters(in: .whitespaces).isEmpty && category == nil
        let visibleCategories = category == "Crews" ? [] : categories.filter { category == nil || $0 == category }
        return TileGrid {
            if categories.count > 1 {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        CategoryChip(title: "All", isOn: category == nil) { category = nil }
                        CategoryChip(title: "Crews", isOn: category == "Crews") {
                            category = category == "Crews" ? nil : "Crews"
                        }
                        ForEach(categories, id: \.self) { name in
                            CategoryChip(title: name, isOn: category == name) {
                                category = category == name ? nil : name
                            }
                        }
                    }
                }
                .scrollIndicators(.never)
            }

            // Hero gallery first: four big showcase cards with tinted character backdrops.
            if isBrowsingAll {
                let featured = TeammateCatalog.featured.compactMap { id in templates.first { $0.id == id } }
                if !featured.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Featured")
                            .font(Theme.title)
                            .foregroundStyle(Theme.text)
                        LazyVGrid(
                            columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: 4),
                            alignment: .leading, spacing: 14
                        ) {
                            ForEach(featured) { template in
                                FeaturedCard(template: template, onOpen: { open = template.id }) { add(template) }
                            }
                        }
                    }
                }
            }

            ForEach(visibleCategories, id: \.self) { name in
                let allInSection = templates.filter { $0.category == name }
                let collapsed = isBrowsingAll && !expandedCategories.contains(name) && allInSection.count > 4
                let shown = collapsed ? Array(allInSection.prefix(4)) : allInSection
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        HStack(spacing: 7) {
                            Text(name)
                                .font(Theme.title)
                                .foregroundStyle(Theme.text)
                            Text("\(allInSection.count)")
                                .font(Theme.rowDetail.monospacedDigit())
                                .foregroundStyle(Theme.tertiary)
                        }
                        Spacer()
                        if isBrowsingAll, allInSection.count > 4 {
                            Button(collapsed ? "View all" : "Show less") {
                                if collapsed { expandedCategories.insert(name) } else { expandedCategories.remove(name) }
                            }
                            .buttonStyle(TextLinkStyle(color: Theme.secondary))
                            .font(Theme.control)
                        }
                    }
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: 2),
                        alignment: .leading, spacing: 12
                    ) {
                        ForEach(shown) { template in
                            TemplateCard(template: template, onOpen: { open = template.id }) { add(template) }
                        }
                    }
                }
            }

            if isBrowsingAll || category == "Crews" {
                CrewPacksSection(
                    onAddCrew: { crew in
                        model.addCrew(from: crew)
                        onAdded()
                    },
                    onBuildCustom: { buildingCrew = true }
                )
            }

            if templates.isEmpty {
                Text("No teammate matches “\(query)”. Start one from scratch with the + in the sidebar.")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.tertiary)
            }

            GridSection("From elsewhere") {
                ImportTile { model.importingCrew = true }
            }
        }
        .onChange(of: query) { category = nil }
    }

    private func add(_ template: TeammateTemplate) {
        let added = model.addAgent(from: template)
        model.greetNewTeammate(added.id)
        onAdded()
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
                .background(Theme.selected.shown(when: isOn), in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.hairlineStrong.shown(when: !isOn), lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .clickable()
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
        if taught.skills > 0 { parts.append(taught.skills == 1 ? "1 skill" : "\(taught.skills) skills") }
        if taught.routines > 0 { parts.append(taught.routines == 1 ? "1 routine, paused" : "\(taught.routines) routines, paused") }
        taughtNote = "\(agent.name) now has " + parts.inWords + "."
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

                let templateSkills = template.skills.compactMap(SkillCatalog.template(id:))
                if !templateSkills.isEmpty {
                    DetailSection("Skills") {
                        ForEach(templateSkills) { skill in
                            DetailRow(symbol: skill.symbol, title: skill.name, detail: skill.summary)
                        }
                        DetailNote("Installed and switched on for this teammate automatically; loaded on demand when a task matches.")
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

/// A showcase card for featured teammates: a rich tinted backdrop behind the character, then
/// its name, role and quick Add button on a crisp concentric tile.
private struct FeaturedCard: View {
    @Environment(\.colorScheme) private var scheme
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
        let tint = Theme.tint(template.tint)
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(
                        RadialGradient(
                            colors: [
                                tint.opacity(scheme == .dark ? 0.34 : 0.24),
                                tint.opacity(scheme == .dark ? 0.12 : 0.08),
                            ],
                            center: .center,
                            startRadius: 8,
                            endRadius: 110
                        )
                    )
                AgentAvatar(agent: preview, size: 70)
            }
            .frame(height: 118)

            HStack(alignment: .center, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(template.name)
                        .font(Theme.bodyEmphasis)
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.9)
                    Text(template.role)
                        .font(Theme.smallDetail)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 2)
                Button(action: onAdd) { PillLabel(text: "Add") }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel("Add \(template.name) to the crew")
            }
            .padding(.horizontal, 2)
            .padding(.bottom, 2)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(hovering ? Theme.hover : Theme.raised.opacity(0.55))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(hovering ? Theme.hairlineStrong : Theme.hairline, lineWidth: 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .onTapGesture(perform: onOpen)
        .clickable()
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .accessibilityAction(named: "Show details", onOpen)
        .gazeBlock()
    }
}

/// An airy editorial directory row for ready-made teammates: character on the left, name, role
/// and concise summary in the middle, Add pill on the right.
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
        HStack(alignment: .top, spacing: 14) {
            AgentAvatar(agent: preview, size: 46)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(template.name)
                            .font(Theme.bodyEmphasis)
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        Text(template.role)
                            .font(Theme.smallDetail)
                            .foregroundStyle(Theme.tertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Button(action: onAdd) { PillLabel(text: "Add") }
                        .buttonStyle(PressableStyle())
                        .accessibilityLabel("Add \(template.name) to the crew")
                }
                Text(template.summary)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(2, reservesSpace: true)
                    .fixedSize(horizontal: false, vertical: true)
                let connectors = template.connectors.compactMap(ConnectorCatalog.template(id:))
                if !connectors.isEmpty || template.routines.first != nil {
                    HStack(spacing: 6) {
                        ForEach(connectors.prefix(3)) { connector in
                            ConnectorIcon(template: connector, size: 18)
                        }
                        if let routine = template.routines.first {
                            Label(routine.schedule.summary, systemImage: "clock")
                                .font(Theme.chip)
                                .foregroundStyle(Theme.tertiary)
                                .lineLimit(1)
                                .help("Comes with the routine “\(routine.title)”, paused until you switch it on.")
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Theme.hover.shown(when: hovering))
        )
        // The row opens the detail; the Add pill inside it still adds right away.
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture(perform: onOpen)
        .clickable()
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .accessibilityAction(named: "Show details", onOpen)
        .gazeBlock()
    }
}
