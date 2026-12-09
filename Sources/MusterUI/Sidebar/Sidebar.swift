import MusterCore
import SwiftUI

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @Binding var query: String
    let onNewTeammate: () -> Void
    let onNewRoom: () -> Void
    let onEdit: (Agent) -> Void
    let onEditRoom: (Room) -> Void
    let onOpenLibrary: () -> Void
    let onOpenProfile: () -> Void
    let onOpenPalette: () -> Void
    var userName: String
    var now: Date = .now

    private var needle: String { query.trimmingCharacters(in: .whitespaces) }

    /// Hidden teammates stay out unless the person shows them, or a search finds them.
    private var visibleAgents: [Agent] {
        guard !needle.isEmpty else { return model.agents.filter { !$0.isHidden || showsHidden } }
        return model.agents.filter { agent in
            agent.name.localizedCaseInsensitiveContains(needle)
                || agent.role.localizedCaseInsensitiveContains(needle)
                || model.messages(for: agent.id).contains { $0.content.localizedCaseInsensitiveContains(needle) }
        }
    }

    /// The list itself is not redrawn as a room's reply streams in; each row reads its own room.
    private var visibleRooms: [Room] {
        guard !needle.isEmpty else { return model.roomList }
        return model.rooms.filter { room in
            room.name.localizedCaseInsensitiveContains(needle)
                || room.messages.contains { $0.content.localizedCaseInsensitiveContains(needle) }
        }
    }

    @State private var renamingFolderID: UUID?
    /// The selection slides from row to row instead of jumping.
    @Namespace private var selection
    @State private var showsHidden = false

    private var pinnedAgents: [Agent] { visibleAgents.filter(\.isPinned) }
    private var hiddenCount: Int { model.agents.filter(\.isHidden).count }

    private var visibleIDs: Set<UUID> {
        Set(visibleAgents.map(\.id) + visibleRooms.map(\.id))
    }

    private var filedIDs: Set<UUID> { Set(model.folders.flatMap(\.memberIDs)) }
    private var looseRooms: [Room] { visibleRooms.filter { !filedIDs.contains($0.id) } }
    private var looseAgents: [Agent] { visibleAgents.filter { !filedIDs.contains($0.id) && !$0.isPinned } }

    private func roomRow(_ listed: Room) -> some View {
        // Read here, inside the row, so only this row follows the room's words; RoomRow takes only
        // what it shows, so it is drawn again only when that changes, not with every word.
        let room = model.room(listed.id) ?? listed
        let members = room.memberIDs.compactMap { model.agent($0) }
        let speaker = model.roomSpeakers[room.id].flatMap { model.agent($0) }
        return RoomRow(
            name: room.name,
            members: members,
            speaker: speaker,
            detail: RoomRow.detail(of: room, members: members, speaker: speaker),
            draftPreview: model.draftPreview(for: room.id),
            lastAt: room.messages.last?.createdAt,
            isSelected: model.selectedRoomID == room.id,
            pill: selection,
            now: now
        )
        .equatable()
        .onTapGesture { withAnimation(Theme.settle) { model.selectedRoomID = room.id } }
        .clickable()
        .draggable(room.id.uuidString)
        .contextMenu {
            Button("Edit Room…", systemImage: "pencil") { onEditRoom(room) }
            MoveToMenu(memberID: room.id) { renamingFolderID = $0 }
            Button("Clear Conversation", systemImage: "eraser") { model.clearRoom(room.id) }
            Divider()
            Button("Delete Room", systemImage: "trash", role: .destructive) { model.deleteRoom(room.id) }
        }
    }

    private func agentRow(_ agent: Agent, waitingItems: [AttentionItem]) -> some View {
        AgentRow(
            agent: agent,
            last: model.messages(for: agent.id).last,
            isWorking: model.isStreaming(agent.id),
            isWaiting: model.isWaitingForApproval(agent.id),
            waitingCount: waitingItems.count,
            waitingLabel: waitingItems.first?.kind.label,
            unread: model.unreadCount(agent.id),
            draftPreview: model.draftPreview(for: agent.id),
            isSelected: model.selectedAgentID == agent.id,
            pill: selection,
            now: now
        )
        .opacity(agent.isHidden ? 0.55 : 1)
        .onTapGesture { withAnimation(Theme.settle) { model.selectedAgentID = agent.id } }
        .clickable()
        .draggable(agent.id.uuidString)
        .contextMenu {
            Button("Edit Teammate…", systemImage: "pencil") { onEdit(agent) }
            Button("Duplicate Teammate", systemImage: "plus.square.on.square") { model.duplicateAgent(agent.id) }
            Button(agent.isPinned ? "Unpin" : "Pin to Top", systemImage: agent.isPinned ? "pin.slash" : "pin") {
                model.setPinned(!agent.isPinned, agent.id)
            }
            MoveToMenu(memberID: agent.id) { renamingFolderID = $0 }
            Button(agent.isHidden ? "Show in Sidebar" : "Hide from Sidebar", systemImage: agent.isHidden ? "eye" : "eye.slash") {
                model.setHidden(!agent.isHidden, agent.id)
            }
            Button("Clear Conversation", systemImage: "eraser") { model.clearConversation(agent.id) }
            Divider()
            Button("Delete Teammate", systemImage: "trash", role: .destructive) { model.deleteAgent(agent.id) }
        }
    }

    /// Dropped on Rooms or Teammates: out of any folder.
    private func unfile(_ items: [String]) -> Bool {
        let ids = items.compactMap(UUID.init(uuidString:))
        ids.forEach { model.move($0, to: nil) }
        return !ids.isEmpty
    }

    var body: some View {
        let waiting = model.attentionItems
        let waitingByAgent = Dictionary(grouping: waiting, by: \.agentID)
        VStack(spacing: 0) {
            // Title band: traffic lights on the left, new teammate or room on the right.
            HStack {
                Spacer()
                NewMenu(onNewTeammate: onNewTeammate, onNewRoom: onNewRoom) {
                    renamingFolderID = model.addFolder().id
                }
            }
            .frame(height: Theme.titleBand)
            .padding(.horizontal, 10)
            .background(WindowDragArea())

            SearchField(text: $query, onOpenPalette: onOpenPalette)
                .padding(.horizontal, 14)
                .padding(.bottom, 6)

            // A place, not a teammate: up with search, where the window's other places would be.
            NavRow(title: "Library", symbol: "square.grid.2x2", shortcut: "⇧⌘K",
                   help: "Connectors, skills and ready-made teammates", action: onOpenLibrary)
                .padding(.horizontal, 8)
                .padding(.bottom, 8)

            // Unified "Waiting for you" strip: zero height when nothing needs the person.
            if needle.isEmpty {
                AttentionStrip(
                    items: waiting,
                    agents: Dictionary(uniqueKeysWithValues: model.agents.map { ($0.id, $0) })
                ) { item in
                    withAnimation(Theme.settle) { model.selectedAgentID = item.agentID }
                }
                .equatable()
            }

            ScrollView {
                LazyVStack(spacing: 2) {
                    // Pinned teammates sit up top as faces, the ones the person talks to most.
                    if !pinnedAgents.isEmpty {
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(PinnedFace.width), spacing: 6), count: min(pinnedAgents.count, 3)), spacing: 6) {
                            ForEach(pinnedAgents) { agent in
                                PinnedFace(
                                    agent: agent,
                                    isWorking: model.isStreaming(agent.id),
                                    isWaiting: model.isWaitingForApproval(agent.id),
                                    waitingCount: waitingByAgent[agent.id]?.count ?? 0,
                                    unread: model.unreadCount(agent.id),
                                    isSelected: model.selectedAgentID == agent.id
                                )
                                .onTapGesture { withAnimation(Theme.settle) { model.selectedAgentID = agent.id } }
                                .clickable()
                                .contextMenu {
                                    Button("Edit Teammate…", systemImage: "pencil") { onEdit(agent) }
                                    Button("Unpin", systemImage: "pin.slash") { model.setPinned(false, agent.id) }
                                    Button("Clear Conversation", systemImage: "eraser") { model.clearConversation(agent.id) }
                                }
                            }
                        }
                        .padding(.bottom, 10)
                    }
                    ForEach(model.folders) { folder in
                        let members = folder.memberIDs.filter { visibleIDs.contains($0) }
                        // While searching, a folder shows only when something in it matches.
                        if needle.isEmpty || !members.isEmpty {
                            FolderHeader(
                                folder: folder,
                                isOpen: !folder.isCollapsed || !needle.isEmpty,
                                renaming: $renamingFolderID
                            )
                            .padding(.top, folder.id == model.folders.first?.id ? 0 : 10)
                            if !folder.isCollapsed || !needle.isEmpty {
                                ForEach(members, id: \.self) { id in
                                    if let room = visibleRooms.first(where: { $0.id == id }) {
                                        roomRow(room)
                                    } else if let agent = visibleAgents.first(where: { $0.id == id }), !agent.isPinned {
                                        agentRow(agent, waitingItems: waitingByAgent[agent.id] ?? [])
                                    }
                                }
                            }
                        }
                    }
                    if !looseRooms.isEmpty {
                        SectionLabel("Rooms")
                            .padding(.top, model.folders.isEmpty ? 0 : 10)
                            .dropDestination(for: String.self) { items, _ in unfile(items) }
                        ForEach(looseRooms) { roomRow($0).dropDestination(for: String.self) { items, _ in unfile(items) } }
                    }
                    if !looseAgents.isEmpty, !looseRooms.isEmpty || !model.folders.isEmpty {
                        SectionLabel("Teammates")
                            .padding(.top, 10)
                            .dropDestination(for: String.self) { items, _ in unfile(items) }
                    }
                    // Dropping on any loose row takes a teammate out of its folder, not only the heading.
                    ForEach(looseAgents) { agentRow($0, waitingItems: waitingByAgent[$0.id] ?? []).dropDestination(for: String.self) { items, _ in unfile(items) } }
                    if needle.isEmpty, hiddenCount > 0 {
                        Button {
                            withAnimation(Theme.settle) { showsHidden.toggle() }
                        } label: {
                            Label(showsHidden ? "Hide them again" : (hiddenCount == 1 ? "1 hidden" : "\(hiddenCount) hidden"),
                                  systemImage: showsHidden ? "eye.slash" : "eye")
                                .font(Theme.rowDetail)
                                .foregroundStyle(Theme.tertiary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .frame(height: 30)
                        }
                        .buttonStyle(PressableStyle())
                        .padding(.top, 6)
                    }
                    if visibleAgents.isEmpty && visibleRooms.isEmpty {
                        Text(query.isEmpty ? "No teammates yet." : "Nothing matches “\(query)”.")
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.tertiary)
                            .padding(.top, 24)
                    }
                }
                .padding(.horizontal, 8)
                .animation(Theme.settle, value: model.folders)
            }
            .scrollIndicators(.never)

            HStack(spacing: 4) {
                FooterRow(action: onOpenProfile, help: "Your profile and settings") {
                    UserBadge(name: userName)
                    Spacer(minLength: 0)
                }
                ConnectAppsButton(connectors: model.connectors.filter(\.enabled))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .overlay(alignment: .top) {
                Rectangle().fill(Theme.hairline).frame(height: 1)
            }
        }
        .frame(width: Theme.sidebarWidth)
        .background(Theme.sidebar)
    }
}

/// A pinned teammate as a face with its name under it: selected, it sits on the row tint; working
/// or with news, it says so as its row would.
private struct PinnedFace: View {
    static let width: CGFloat = 80
    let agent: Agent
    let isWorking: Bool
    let isWaiting: Bool
    var waitingCount = 0
    let unread: Int
    let isSelected: Bool
    @State private var hovering = false

    private var needsAttention: Bool { isWaiting || waitingCount > 0 }
    private var badgeWaitingCount: Int { max(waitingCount, isWaiting ? 1 : 0) }

    var body: some View {
        VStack(spacing: 5) {
            AgentAvatar(
                agent: agent, size: 52,
                mood: needsAttention ? .idle : isWorking ? .working : .idle,
                gaze: needsAttention ? CGPoint(x: 0, y: -0.8) : nil
            )
            .overlay(alignment: .bottomTrailing) {
                if badgeWaitingCount > 0 {
                    WaitingBadge(count: badgeWaitingCount).offset(x: 4, y: 2)
                } else if isWorking {
                    WorkingBubble(tint: Theme.tint(agent.tint)).offset(x: 6, y: 3)
                } else if unread > 0 {
                    UnreadBadge(count: unread).offset(x: 4, y: 2)
                }
            }
            Text(agent.name)
                .font(Theme.tileName)
                .foregroundStyle(needsAttention ? Theme.tint(.amber) : Theme.text)
                .lineLimit(1)
        }
        .frame(width: Self.width)
        .padding(.vertical, 8)
        .background(
            isSelected ? Theme.selected : hovering ? Theme.hover : .clear,
            in: RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous)
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .help(agent.role.isEmpty ? agent.name : "\(agent.name) · \(agent.role)")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// Beside the person at the foot of the sidebar: the apps the crew can use, as their icons, and a
/// way to the connectors to add more.
private struct ConnectAppsButton: View {
    let connectors: [Connector]
    @State private var hovering = false

    var body: some View {
        Button {
            NotificationCenter.default.post(name: .musterShowLibrary, object: nil, userInfo: ["section": "connectors"])
        } label: {
            HStack(spacing: 6) {
                // With apps in, their icons say it; without, the words do.
                if connectors.isEmpty {
                    Text("Connect apps")
                        .font(Theme.control)
                        .foregroundStyle(Theme.text)
                    Image(systemName: "plus")
                        .font(Theme.Glyph.add)
                        .foregroundStyle(Theme.secondary)
                } else {
                    HStack(spacing: 3) {
                        ForEach(connectors.prefix(3)) { connector in
                            ConnectorIcon(connector: connector, size: 16)
                        }
                    }
                }
            }
            .padding(.horizontal, connectors.isEmpty ? 12 : 9)
            .frame(height: 30)
            .background(hovering ? Theme.hover : Theme.raised, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help(connectors.isEmpty ? "Connect the apps your crew works in" : connectors.map(\.name).joined(separator: ", "))
    }
}

/// A place in the window (the library): its symbol, its name and its shortcut, tinted on hover.
private struct NavRow: View {
    let title: String
    let symbol: String
    let shortcut: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(Theme.Glyph.sidebarRow)
                    .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                    .frame(width: 20)
                Text(title)
                    .font(Theme.rowTitle)
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 8)
                Text(shortcut)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
                    .opacity(hovering ? 1 : 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(
                hovering ? Theme.hover : .clear,
                in: RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .help("\(help) (\(shortcut))")
    }
}

/// A full-width row at the foot of the sidebar: hover tint, row radius, the whole row clickable.
private struct FooterRow<Content: View>: View {
    let action: () -> Void
    let help: String
    @ViewBuilder let content: Content
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) { content }
                .padding(.horizontal, 10)
                .frame(height: 48)
                .background(
                    hovering ? Theme.hover : .clear,
                    in: RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .help(help)
    }
}

/// A row's ground: the selection, which slides between rows when they share `pill`, or the
/// hover tint.
struct RowBackground: View {
    let selected: Bool
    let hovering: Bool
    let pill: Namespace.ID?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous)
        if selected {
            if let pill {
                shape.fill(Theme.selected).matchedGeometryEffect(id: "selection", in: pill)
            } else {
                shape.fill(Theme.selected)
            }
        } else if hovering {
            shape.fill(Theme.hover)
        }
    }
}

private struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(Theme.menuSection)
            .foregroundStyle(Theme.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.top, 2)
            .padding(.bottom, 4)
    }
}

private struct SearchField: View {
    @Binding var text: String
    let onOpenPalette: () -> Void
    @FocusState private var focused: Bool
    @State private var hoveringKeycap = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(Theme.Glyph.sidebarSearch)
                .foregroundStyle(Theme.tertiary)
            TextField("Search", text: $text)
                .textFieldStyle(.plain)
                .font(Theme.rowDetail)
                .focused($focused)
                .focusEffectDisabled()
            // Clear while typing; quiet ⌘K keycap at rest for instant Command Palette discovery.
            ZStack {
                if !text.isEmpty {
                    Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(Theme.Glyph.clearField)
                            .foregroundStyle(Theme.tertiary)
                    }
                    .buttonStyle(.quiet)
                    .accessibilityLabel("Clear search")
                } else {
                    Button(action: onOpenPalette) {
                        Text("⌘K")
                            .font(Theme.tag)
                            .foregroundStyle(hoveringKeycap ? Theme.text : Theme.tertiary)
                            .padding(.horizontal, 5)
                            .frame(height: 18)
                            .background(
                                hoveringKeycap ? Theme.selected : Theme.canvas.opacity(0.75),
                                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .strokeBorder(Theme.hairlineStrong, lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(.plain)
                    .onHover { hoveringKeycap = $0 }
                    .animation(Theme.quick, value: hoveringKeycap)
                    .clickable()
                    .help("Quick Open (⌘K)")
                    .accessibilityLabel("Quick Open")
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(Theme.raised.opacity(focused ? 1 : 0.7), in: RoundedRectangle(cornerRadius: 9))
        .animation(Theme.quick, value: focused)
    }
}
