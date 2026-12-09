import AppKit
import MusterCore
import SwiftUI

/// Spotlight-style Command Palette (⌘K): jump in one keystroke between teammates, rooms,
/// attention items, recent projects, quick actions, and Settings pages.
struct CommandPalette: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.flatSurfaces) private var flatSurfaces

    let initialQuery: String
    let onDismiss: () -> Void
    let callbacks: PaletteCallbacks

    @State private var query: String
    @State private var baseEntries: [PaletteEntry] = []
    @State private var filteredEntries: [PaletteEntry] = []
    @State private var groupedEntries: [(section: PaletteSection, items: [PaletteEntry])] = []
    @State private var selectedID: String?
    /// Incremented only on keyboard navigation or query reset so hovering a row never scrolls the list.
    @State private var scrollTargetID: String?
    @State private var scrollToken = 0
    @FocusState private var searchFocused: Bool

    init(
        initialQuery: String = "",
        onDismiss: @escaping () -> Void,
        onNewTeammate: @escaping () -> Void,
        onNewRoom: @escaping () -> Void,
        onCreateCodeReviewCrew: @escaping () -> Void,
        onReviewGitHubPR: @escaping () -> Void,
        onOpenLibrary: @escaping (LibraryView.Section) -> Void,
        onOpenSettings: @escaping (SettingsView.Tab) -> Void,
        onOpenOnboarding: @escaping () -> Void
    ) {
        self.initialQuery = initialQuery
        self.onDismiss = onDismiss
        self.callbacks = PaletteCallbacks(
            onNewTeammate: onNewTeammate,
            onNewRoom: onNewRoom,
            onCreateCodeReviewCrew: onCreateCodeReviewCrew,
            onReviewGitHubPR: onReviewGitHubPR,
            onOpenLibrary: onOpenLibrary,
            onOpenSettings: onOpenSettings,
            onOpenOnboarding: onOpenOnboarding
        )
        _query = State(initialValue: initialQuery)
    }

    private var displayedEntries: [PaletteEntry] {
        // Snapshots render a single pass before onAppear commits state updates; compute inline there.
        if baseEntries.isEmpty, flatSurfaces {
            let base = CommandPaletteBuilder.baseEntries(model: model, callbacks: callbacks)
            return CommandPaletteBuilder.filter(base: base, query: query, model: model)
        }
        return filteredEntries
    }

    private var displayedGroups: [(section: PaletteSection, items: [PaletteEntry])] {
        if baseEntries.isEmpty, flatSurfaces {
            return CommandPaletteBuilder.grouped(entries: displayedEntries, query: query)
        }
        return groupedEntries
    }

    private var activeID: String? {
        let items = displayedEntries
        if let selectedID, items.contains(where: { $0.id == selectedID }) {
            return selectedID
        }
        return items.first?.id
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(scheme == .dark ? 0.42 : 0.18)
                .ignoresSafeArea()
                .onTapGesture(perform: onDismiss)

            VStack(spacing: 0) {
                searchBar
                Rectangle().fill(Theme.hairline).frame(height: 1)
                resultsList
                Rectangle().fill(Theme.hairline).frame(height: 1)
                footerBar
            }
            .frame(width: Theme.cardWidth)
            .frame(maxHeight: 444)
            .glassSurface(RoundedRectangle(cornerRadius: 16, style: .continuous), fallback: Theme.canvas, ring: true)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(scheme == .dark ? 0.5 : 0.18), radius: 28, y: 14)
            .padding(.top, 64)
            .padding(.bottom, 20)
        }
        .onAppear {
            rebuildBaseAndFilter()
            searchFocused = true
        }
        .onChange(of: query) {
            applyFilter(resetScroll: true)
        }
        .onKeyPress(.downArrow) {
            moveSelection(by: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            moveSelection(by: -1)
            return .handled
        }
        .onKeyPress(.return) {
            runSelected()
            return .handled
        }
        .onKeyPress(.escape) {
            onDismiss()
            return .handled
        }
    }

    // MARK: - Sections

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(Theme.Glyph.settingsRow)
                .foregroundStyle(Theme.secondary)
            TextField("Jump to teammate, room, project, or action…", text: $query)
                .textFieldStyle(.plain)
                .font(Theme.body)
                .foregroundStyle(Theme.text)
                .focused($searchFocused)
                .focusEffectDisabled()
                .onSubmit { runSelected() }
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(Theme.Glyph.clearField)
                        .foregroundStyle(Theme.tertiary)
                }
                .buttonStyle(.quiet)
                .accessibilityLabel("Clear search")
            }
            Button(action: onDismiss) {
                Text("esc")
                    .font(Theme.tag)
                    .foregroundStyle(Theme.tertiary)
                    .padding(.horizontal, 6)
                    .frame(height: 20)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            .buttonStyle(.quiet)
            .help("Close (Escape)")
            .accessibilityLabel("Close Quick Open")
        }
        .padding(.horizontal, 16)
        .frame(height: 50)
    }

    private var resultsList: some View {
        let items = displayedEntries
        let groups = displayedGroups
        let currentActive = activeID
        let showHeaders = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if items.isEmpty {
                        VStack(spacing: 6) {
                            Text("No matches for “\(query)”")
                                .font(Theme.rowTitle)
                                .foregroundStyle(Theme.secondary)
                            Text("Try a teammate name, room, project folder, or Settings page.")
                                .font(Theme.rowDetail)
                                .foregroundStyle(Theme.tertiary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 44)
                    } else {
                        ForEach(groups, id: \.section) { group in
                            if showHeaders {
                                Text(group.section.rawValue)
                                    .font(Theme.menuSection)
                                    .foregroundStyle(Theme.tertiary)
                                    .padding(.horizontal, 12)
                                    .padding(.top, group.section == groups.first?.section ? 6 : 10)
                                    .padding(.bottom, 3)
                            }
                            ForEach(group.items) { entry in
                                PaletteRow(
                                    entry: entry,
                                    active: entry.id == currentActive,
                                    onHoverSelect: { selectedID = entry.id },
                                    onRun: { run(entry) }
                                )
                                .id(entry.id)
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 6)
                .padding(.bottom, 10)
            }
            .scrollIndicators(.automatic)
            .onChange(of: scrollToken) {
                if let target = scrollTargetID {
                    withAnimation(reduceMotion ? nil : Theme.quick) {
                        proxy.scrollTo(target)
                    }
                }
            }
        }
    }

    private var footerBar: some View {
        let count = displayedEntries.count
        return HStack(spacing: 14) {
            PaletteKeyLegend(key: "↑↓", label: "Navigate")
            PaletteKeyLegend(key: "↩", label: "Open")
            PaletteKeyLegend(key: "esc", label: "Close")
            Spacer()
            Text("\(count) \(count == 1 ? "result" : "results")")
                .font(Theme.caption)
                .foregroundStyle(Theme.tertiary)
                .monospacedDigit()
        }
        .padding(.horizontal, 14)
        .frame(height: 30)
        .background(Theme.sidebar.opacity(0.6))
    }

    // MARK: - State & Navigation

    private func rebuildBaseAndFilter() {
        baseEntries = CommandPaletteBuilder.baseEntries(model: model, callbacks: callbacks)
        applyFilter(resetScroll: false)
    }

    private func applyFilter(resetScroll: Bool) {
        let filtered = CommandPaletteBuilder.filter(base: baseEntries, query: query, model: model)
        filteredEntries = filtered
        groupedEntries = CommandPaletteBuilder.grouped(entries: filtered, query: query)
        let first = filtered.first?.id
        selectedID = first
        if resetScroll, let first {
            scrollTargetID = first
            scrollToken += 1
        }
    }

    private func moveSelection(by delta: Int) {
        let items = displayedEntries
        guard !items.isEmpty else { return }
        guard let current = activeID, let index = items.firstIndex(where: { $0.id == current }) else {
            let first = items.first?.id
            selectedID = first
            scrollTargetID = first
            scrollToken += 1
            return
        }
        let next = (index + delta + items.count) % items.count
        let target = items[next].id
        selectedID = target
        scrollTargetID = target
        scrollToken += 1
    }

    private func runSelected() {
        guard let id = activeID, let entry = displayedEntries.first(where: { $0.id == id }) else { return }
        run(entry)
    }

    private func run(_ entry: PaletteEntry) {
        onDismiss()
        entry.perform()
    }
}

private struct PaletteRow: View {
    let entry: PaletteEntry
    let active: Bool
    let onHoverSelect: () -> Void
    let onRun: () -> Void

    var body: some View {
        Button(action: onRun) {
            HStack(spacing: 10) {
                leadingVisual
                    .frame(width: 24, height: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.title)
                        .font(Theme.rowTitle)
                        .foregroundStyle(active ? Color.white : Theme.text)
                        .lineLimit(1)
                    if !entry.subtitle.isEmpty {
                        Text(entry.subtitle)
                            .font(Theme.smallDetail)
                            .foregroundStyle(active ? Color.white.opacity(0.82) : Theme.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if case let .agent(_, status) = entry.visual, let status {
                    Text(status)
                        .font(Theme.tag)
                        .foregroundStyle(active ? Color.white : (status == "Waiting" ? Theme.tint(.amber) : Theme.secondary))
                        .padding(.horizontal, 6)
                        .frame(height: 18)
                        .background(
                            active ? Color.white.opacity(0.18) : Theme.raised,
                            in: Capsule()
                        )
                }
                if let shortcut = entry.shortcut {
                    Text(shortcut)
                        .font(Theme.caption)
                        .foregroundStyle(active ? Color.white.opacity(0.82) : Theme.tertiary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                active ? Color.accentColor : Color.clear,
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering { onHoverSelect() }
        }
        .clickable()
    }

    @ViewBuilder
    private var leadingVisual: some View {
        switch entry.visual {
        case let .agent(agent, _):
            AgentAvatar(agent: agent, size: 22, mood: .idle, gaze: .zero)
        case let .room(_, members):
            RoomAvatar(members: members, size: 22)
        case let .attention(agent, symbol):
            if let agent {
                AgentAvatar(agent: agent, size: 22, mood: .idle, gaze: CGPoint(x: 0, y: -0.6))
                    .overlay(alignment: .topTrailing) {
                        Circle().fill(Theme.tint(.amber)).frame(width: 7, height: 7).offset(x: 2, y: -2)
                    }
            } else {
                Image(systemName: symbol)
                    .font(Theme.Glyph.panelRow)
                    .foregroundStyle(active ? Color.white : Theme.tint(.amber))
            }
        case let .symbol(name):
            Image(systemName: name)
                .font(Theme.Glyph.sidebarRow)
                .foregroundStyle(active ? Color.white : Theme.secondary)
        }
    }
}

private struct PaletteKeyLegend: View {
    let key: String
    let label: String

    var body: some View {
        HStack(spacing: 4) {
            Text(key)
                .font(Theme.tag)
                .foregroundStyle(Theme.secondary)
                .padding(.horizontal, 4)
                .frame(height: 16)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            Text(label)
                .font(Theme.caption)
                .foregroundStyle(Theme.tertiary)
        }
    }
}
