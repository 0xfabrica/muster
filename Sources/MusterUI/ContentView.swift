import MusterCore
import SwiftUI

public struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var editingAgent: Agent?
    @State private var newAgentID: UUID?
    @State private var editingRoom: Room?
    @State private var query = ""
    @State private var library: LibraryView.Section?
    /// The settings list takes the sidebar's place; the page fills the rest.
    @State private var showingSettings = false
    /// The page Settings opens on: the profile from the sidebar, another page when something asks.
    @State private var settingsTab: SettingsView.Tab = .profile
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Fixed clock and name for snapshots; live values otherwise.
    var now: Date?
    /// Overrides the name from Settings (snapshots use a fixed one).
    var userName: String?
    /// Text already in the message field, for snapshots of the @ and / menu.
    var draft: String?
    /// For screenshots: open the chat replying to its last teammate message.
    var replying = false
    /// For snapshots: force the first-launch onboarding at a specific step.
    var onboardingStep: Int?
    /// Re-opened manually via Help ▸ Setup Assistant… or Command Palette (⌘K).
    @State private var showingOnboarding = false
    /// Spotlight-style Command Palette (⌘K).
    @State private var showingPalette = false
    /// Initial search string when snapshots open the Command Palette.
    var paletteQuery: String?
    /// Target room when launching "Review GitHub PR…" from the Command Palette.
    @State private var reviewingPRRoomID: UUID?
    /// Back/forward navigation history for ⌘[ and ⌘].
    private enum NavTarget: Equatable { case agent(UUID), room(UUID) }
    @State private var navBack: [NavTarget] = []
    @State private var navForward: [NavTarget] = []
    @State private var lastNavTarget: NavTarget?
    @State private var navigatingHistory = false
    /// A file a message pointed at, shown over the window until it is closed.
    @State private var previewedFile: PreviewedFile?

    /// Newer versions of the person's coding tools. Snapshots pass their own and check nothing.
    @State private var updates: BrainUpdates

    public init(now: Date? = nil, userName: String? = nil, draft: String? = nil, replying: Bool = false, profile: Bool = false, library: LibraryView.Section? = nil, updates: [BrainUpdate]? = nil, onboardingStep: Int? = nil, palette: Bool = false, paletteQuery: String? = nil) {
        self.replying = replying
        self.onboardingStep = onboardingStep
        self.paletteQuery = paletteQuery
        _updates = State(initialValue: BrainUpdates(seeded: updates ?? (now == nil ? nil : [])))
        _showingSettings = State(initialValue: profile)
        _library = State(initialValue: library)
        _showingPalette = State(initialValue: palette)
        self.now = now
        self.userName = userName
        self.draft = draft
    }

    public var body: some View {
        withNavNotifications(withAppNotifications(withSheets(stage)))
    }

    private var stage: some View {
        Group {
            if let forcedStep = onboardingStep {
                OnboardingView(initialStep: OnboardingView.Step(rawValue: forcedStep) ?? .teammate)
                    .transition(.opacity)
            } else if showingOnboarding {
                OnboardingView(onDismiss: { showingOnboarding = false })
                    .transition(.opacity)
            } else if model.needsOnboarding {
                OnboardingView()
                    .transition(.opacity)
            } else if showingSettings {
                SettingsView(startOn: settingsTab, embedded: true, now: now, onClose: { showingSettings = false })
                    .id(settingsTab)
                    .transition(.place(reduceMotion: reduceMotion))
            } else if let library {
                LibraryView(section: library, embedded: true, onClose: { self.library = nil })
                    .id(library)
                    .transition(.place(reduceMotion: reduceMotion))
            } else {
                crew
                    .transition(.place(reduceMotion: reduceMotion))
            }
        }
        .animation(Theme.page, value: place)
        .overlay(alignment: .topTrailing) { UpdateNotices(updates: updates) }
        .task {
            await model.preloadLocalBrainModels()
            await updates.check()
        }
        .ignoresSafeArea()
        // An @mention opens that teammate's chat, with its panel showing who it is.
        .environment(\.openURL, OpenURLAction { url in
            // A path in a message opens that file over the chat.
            if let file = FileLink.file(at: url) {
                previewedFile = PreviewedFile(url: file)
                return .handled
            }
            if url == TeammateLink.person {
                NotificationCenter.default.post(name: .musterShowSettings, object: nil, userInfo: ["tab": SettingsView.Tab.profile.rawValue])
                return .handled
            }
            guard let id = TeammateLink.teammate(in: url), model.agent(id) != nil else { return .systemAction }
            UserDefaults.standard.set(true, forKey: "showsTeammatePanel")
            UserDefaults.standard.set("overview", forKey: "teammatePanelTab")
            model.selectedAgentID = id
            return .handled
        })
        // Faces sit still unless their teammate works or the pointer is near: a crew blinking on
        // its own kept the window drawing all the time and held replies back (ADR 0037).
        .environment(\.avatarsStill, true)
        .overlay(alignment: .top) {
            if let note = model.recoveryNote {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "arrow.uturn.backward.circle.fill")
                        .foregroundStyle(Theme.tint(.amber))
                    Text(note)
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        model.recoveryNote = nil
                    } label: {
                        Image(systemName: "xmark").font(Theme.Glyph.dismiss).foregroundStyle(Theme.tertiary)
                    }
                    .buttonStyle(.quiet)
                    .help("Got it")
                }
                .padding(12)
                .frame(maxWidth: 520)
                .glassSurface(RoundedRectangle(cornerRadius: 14, style: .continuous), fallback: Theme.raised, ring: true)
                .padding(.top, 60)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .overlay(alignment: .top) {
            if let error = model.loadError {
                Text(error)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.danger)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10))
                    .padding(.top, 60)
            }
        }
        .overlay {
            if showingPalette {
                CommandPalette(
                    initialQuery: paletteQuery ?? "",
                    onDismiss: { showingPalette = false },
                    onNewTeammate: startNewTeammate,
                    onNewRoom: { editingRoom = draftRoom() },
                    onCreateCodeReviewCrew: {
                        showingSettings = false
                        library = nil
                        _ = model.createCodeReviewCrew()
                    },
                    onReviewGitHubPR: {
                        showingSettings = false
                        library = nil
                        if let currentRoom = model.selectedRoomID ?? model.rooms.first?.id {
                            model.selectedRoomID = currentRoom
                            reviewingPRRoomID = currentRoom
                        } else {
                            let created = model.createCodeReviewCrew()
                            reviewingPRRoomID = created.id
                        }
                    },
                    onOpenLibrary: { section in
                        showingSettings = false
                        library = section
                    },
                    onOpenSettings: { tab in
                        library = nil
                        settingsTab = tab
                        showingSettings = true
                    },
                    onOpenOnboarding: {
                        showingSettings = false
                        library = nil
                        showingOnboarding = true
                    }
                )
                .transition(.opacity)
                .zIndex(50)
            }
        }
    }

    private func withSheets<V: View>(_ content: V) -> some View {
        content
        .sheet(item: $editingAgent, onDismiss: { newAgentID = nil }) { agent in
            AgentEditor(agent: agent, isNew: newAgentID == agent.id) {
                showingSettings = false
                library = nil
            }
        }
        .sheet(item: $editingRoom) { room in
            RoomEditor(room: room)
        }
        .sheet(isPresented: Binding(
            get: { reviewingPRRoomID != nil },
            set: { if !$0 { reviewingPRRoomID = nil } }
        )) {
            if let roomID = reviewingPRRoomID, let room = model.room(roomID) {
                GitHubPRSheet(room: room)
            }
        }
        .sheet(item: $previewedFile) { file in
            FilePreviewSheet(file: file)
        }
        .sheet(isPresented: Binding(
            get: { model.shownTimelineID != nil },
            set: { if !$0 { model.shownTimelineID = nil } }
        )) {
            if let id = model.shownTimelineID { AnswerTimelineSheet(id: id) }
        }
        .sheet(isPresented: Binding(get: { model.importingCrew }, set: { model.importingCrew = $0 })) {
            CrewImportSheet()
        }
    }

    private func withAppNotifications<V: View>(_ content: V) -> some View {
        content
        // Opening a conversation leaves settings and the library, and records ⌘[/⌘] history.
        .onChange(of: model.selectedAgentID) { _, next in
            showingSettings = false; library = nil
            if let next { recordNavigation(.agent(next)) }
        }
        .onChange(of: model.selectedRoomID) { _, next in
            showingSettings = false; library = nil
            if let next { recordNavigation(.room(next)) }
        }
        .onAppear {
            if let roomID = model.selectedRoomID { lastNavTarget = .room(roomID) }
            else if let agentID = model.selectedAgentID { lastNavTarget = .agent(agentID) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .musterShowLibrary)) { note in
            showingSettings = false
            library = (note.userInfo?["section"] as? String).flatMap(LibraryView.Section.init(rawValue:)) ?? .connectors
        }
        .onReceive(NotificationCenter.default.publisher(for: .musterShowSettings)) { note in
            library = nil
            settingsTab = (note.userInfo?["tab"] as? String).flatMap(SettingsView.Tab.init(rawValue:)) ?? .profile
            showingSettings = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .musterNewTeammate)) { _ in
            startNewTeammate()
        }
        .onReceive(NotificationCenter.default.publisher(for: .musterNewRoom)) { _ in
            editingRoom = draftRoom()
        }
        .onReceive(NotificationCenter.default.publisher(for: .musterEditTeammate)) { note in
            if let id = (note.userInfo?["agentID"] as? String).flatMap(UUID.init),
               let agent = model.agent(id) {
                editingAgent = agent
            }
        }
    }

    private func withNavNotifications<V: View>(_ content: V) -> some View {
        content
        .onReceive(NotificationCenter.default.publisher(for: .musterOpenTeammate)) { note in
            if let id = (note.userInfo?["agentID"] as? String).flatMap(UUID.init) {
                model.selectedAgentID = id
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .musterOpenRoom)) { note in
            if let id = (note.userInfo?["roomID"] as? String).flatMap(UUID.init) {
                model.selectedRoomID = id
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .musterCommandPalette)) { _ in
            guard onboardingStep == nil, !model.needsOnboarding, !showingOnboarding else { return }
            showingPalette.toggle()
        }
        .onReceive(NotificationCenter.default.publisher(for: .musterShowOnboarding)) { _ in
            showingPalette = false
            showingSettings = false
            library = nil
            showingOnboarding = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .musterNavBack)) { _ in
            navigateBack()
        }
        .onReceive(NotificationCenter.default.publisher(for: .musterNavForward)) { _ in
            navigateForward()
        }
        .onReceive(NotificationCenter.default.publisher(for: .musterJumpAttention)) { _ in
            jumpToNextAttention()
        }
        .onReceive(NotificationCenter.default.publisher(for: .musterJumpSlot)) { note in
            if let slot = note.userInfo?["slot"] as? Int, slot >= 1 {
                jumpToSlot(slot)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .musterApprovePending)) { _ in
            resolveCurrentPending(approve: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: .musterDenyPending)) { _ in
            resolveCurrentPending(approve: false)
        }
    }

    private func resolveCurrentPending(approve: Bool) {
        if let agentID = model.selectedAgentID, model.resolvePendingApproval(in: agentID, approve: approve) {
            return
        }
        if let first = model.attentionItems.first {
            _ = model.resolvePendingApproval(in: first.agentID, approve: approve)
        }
    }

    private func jumpToNextAttention() {
        guard let first = model.attentionItems.first else { return }
        showingPalette = false
        showingSettings = false
        library = nil
        model.selectedAgentID = first.agentID
    }

    private func recordNavigation(_ target: NavTarget) {
        if navigatingHistory {
            lastNavTarget = target
            return
        }
        if let previous = lastNavTarget, previous != target {
            navBack.append(previous)
            if navBack.count > 40 { navBack.removeFirst() }
            navForward.removeAll()
        }
        lastNavTarget = target
    }

    private func navigateBack() {
        guard let target = navBack.popLast() else { return }
        if let current = lastNavTarget { navForward.append(current) }
        applyNavTarget(target)
    }

    private func navigateForward() {
        guard let target = navForward.popLast() else { return }
        if let current = lastNavTarget { navBack.append(current) }
        applyNavTarget(target)
    }

    private func applyNavTarget(_ target: NavTarget) {
        navigatingHistory = true
        defer { navigatingHistory = false }
        showingPalette = false
        showingSettings = false
        library = nil
        switch target {
        case let .agent(id):
            if model.agent(id) != nil { model.selectedAgentID = id; lastNavTarget = target }
        case let .room(id):
            if model.room(id) != nil { model.selectedRoomID = id; lastNavTarget = target }
        }
    }

    /// ⌘1–⌘9 jumps in sidebar order: pinned teammates, rooms, then remaining visible teammates.
    private func jumpToSlot(_ slot: Int) {
        let visibleAgents = model.agents.filter { !$0.isHidden }
        let ordered: [NavTarget] = visibleAgents.filter(\.isPinned).map { .agent($0.id) }
            + model.roomList.map { .room($0.id) }
            + visibleAgents.filter { !$0.isPinned }.map { .agent($0.id) }
        guard slot - 1 < ordered.count else { return }
        showingPalette = false
        showingSettings = false
        library = nil
        switch ordered[slot - 1] {
        case let .agent(id): model.selectedAgentID = id
        case let .room(id): model.selectedRoomID = id
        }
    }

    /// Which place fills the window, for its transition.
    private var place: String {
        if onboardingStep != nil || showingOnboarding || model.needsOnboarding { return "onboarding" }
        return showingSettings ? "settings" : library.map { "library.\($0.rawValue)" } ?? "crew"
    }

    private var crew: some View {
        HStack(spacing: 0) {
            Sidebar(
                query: $query,
                onNewTeammate: startNewTeammate,
                onNewRoom: { editingRoom = draftRoom() },
                onEdit: { editingAgent = $0 },
                onEditRoom: { editingRoom = $0 },
                onOpenLibrary: { library = .connectors },
                onOpenProfile: { settingsTab = .profile; showingSettings = true },
                onOpenPalette: { showingPalette = true },
                userName: userName ?? model.userName,
                now: now ?? .now
            )

            Rectangle()
                .fill(Theme.hairline)
                .frame(width: 1)

            Group {
                // Switching conversations is instant (no cross-fade) so SwiftUI never lays out
                // two full message timelines and composers side-by-side during a click.
                if let room = model.roomList.first(where: { $0.id == model.selectedRoomID }) {
                    RoomView(
                        listed: room,
                        now: now,
                        initialDraft: draft,
                        onEdit: { editingRoom = model.room(room.id) ?? room },
                        onEditMember: { editingAgent = model.agent($0.id) ?? $0 }
                    )
                    .id(room.id)
                } else if let agent = model.agent(model.selectedAgentID) {
                    ChatView(agent: agent, now: now, initialDraft: draft, initialReply: replying, onEdit: { editingAgent = agent })
                        .id(agent.id)
                } else {
                    EmptyCrew(onNewTeammate: startNewTeammate)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.canvas)
        }
    }

    /// A room not saved yet: the selected teammate (or the first) hosts.
    private func draftRoom() -> Room {
        let host = model.selectedAgentID ?? model.agents.first?.id
        return Room(name: "", memberIDs: host.map { [$0] } ?? [])
    }

    private func startNewTeammate() {
        let draft = model.draftAgent()
        newAgentID = draft.id
        editingAgent = draft
    }
}

private struct EmptyCrew: View {
    let onNewTeammate: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Text("Your crew is empty")
                .font(Theme.display)
                .foregroundStyle(Theme.text)
            Text("Add a teammate and give it one job.")
                .font(Theme.body)
                .foregroundStyle(Theme.secondary)
            Button("New Teammate", action: onNewTeammate)
                .buttonStyle(PrimaryButtonStyle())
                .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { DotField(light: Theme.Dots.corner, ink: Theme.text.opacity(0.35)) }
    }
}

/// Solid, inverted, one per screen at most.
struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PrimaryLabel(configuration: configuration)
    }

    /// The pointing hand and a touch of light on hover, so the main action reads as one.
    private struct PrimaryLabel: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var scheme
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(Theme.primaryButton)
                .foregroundStyle(Theme.userText)
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background(Theme.userBubble, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .brightness(hovering && isEnabled ? (scheme == .dark ? -0.06 : 0.12) : 0)
                .opacity(isEnabled ? 1 : 0.38)
                .contentShape(RoundedRectangle(cornerRadius: 8))
                .scaleEffect(configuration.isPressed && isEnabled && !reduceMotion ? 0.96 : 1)
                .onHover { hovering = $0 }
                .animation(Theme.quick, value: hovering)
                .animation(Theme.quick, value: configuration.isPressed)
                .clickable(isEnabled)
        }
    }
}

extension Notification.Name {
    /// Sent by the File menu; the window adds a teammate and opens its editor.
    public static let musterNewTeammate = Notification.Name("MusterNewTeammate")
    /// Sent by the File menu; the window opens the room editor.
    public static let musterNewRoom = Notification.Name("MusterNewRoom")
    /// Sent by the Window menu; the window opens the library, on `userInfo["section"]` if given.
    public static let musterShowLibrary = Notification.Name("MusterShowLibrary")
    /// Opens Settings on a page; `userInfo["tab"]` is a `SettingsView.Tab` raw value.
    public static let musterShowSettings = Notification.Name("MusterShowSettings")
    /// Sent when a routine's notification is clicked; the window opens that teammate.
    public static let musterOpenTeammate = Notification.Name("MusterOpenTeammate")
    /// Opens the full Teammate editor sheet for `userInfo["agentID"]` from anywhere (e.g. a room popover).
    public static let musterEditTeammate = Notification.Name("MusterEditTeammate")
    public static let musterOpenRoom = Notification.Name("MusterOpenRoom")
    /// Toggles the Spotlight-style Command Palette (⌘K).
    public static let musterCommandPalette = Notification.Name("MusterCommandPalette")
    /// Re-opens the 3-step Setup Assistant (Onboarding) from Help or the Command Palette.
    public static let musterShowOnboarding = Notification.Name("MusterShowOnboarding")
    /// Scrolls a teammate chat or room to a specific message (e.g. from ⌘K message search).
    public static let musterRevealMessage = Notification.Name("MusterRevealMessage")
    /// Navigation shortcuts: ⌘[, ⌘], ⇧⌘A (next waiting), ⌘1–⌘9 (jump slot).
    public static let musterNavBack = Notification.Name("MusterNavBack")
    public static let musterNavForward = Notification.Name("MusterNavForward")
    public static let musterJumpAttention = Notification.Name("MusterJumpAttention")
    public static let musterJumpSlot = Notification.Name("MusterJumpSlot")
    /// Keyboard triage shortcuts: ⌥⌘↩ approve, ⌥⌘⌫ deny the active pending card.
    public static let musterApprovePending = Notification.Name("MusterApprovePending")
    public static let musterDenyPending = Notification.Name("MusterDenyPending")
    /// In-conversation find bar: ⌘F, ⌘G, ⇧⌘G.
    public static let musterFindInConversation = Notification.Name("MusterFindInConversation")
    public static let musterFindNext = Notification.Name("MusterFindNext")
    public static let musterFindPrevious = Notification.Name("MusterFindPrevious")
    /// Toggle the floating Quick Ask panel from menus or the menu bar.
    public static let musterQuickAsk = Notification.Name("MusterQuickAsk")
}
