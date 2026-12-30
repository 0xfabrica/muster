import AppKit
import MusterCore
import SwiftUI

struct RoomHeader: View, Equatable {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Only header fields are compared: a room changes with every piece of a reply, its header does not.
    let roomID: UUID
    let name: String
    let project: URL?
    let hasGitRepo: Bool
    let members: [Agent]
    let speakerIDs: [UUID]
    let isBusy: Bool
    let canSynthesize: Bool
    let hasMessages: Bool
    let memoryCount: Int
    let onQuickReview: (String) -> Void
    let onReviewPR: () -> Void
    let onSynthesize: () -> Void
    let onHandOffFixes: (UUID) -> Void
    let onCompact: () -> Void
    let onClear: () -> Void
    let onMemories: () -> Void
    let onCopyMarkdown: () -> Void
    let onExportMarkdown: () -> Void
    let onEdit: () -> Void
    let onEditMember: (Agent) -> Void

    /// The width left for the chips, measured as the header is laid out.
    @State private var chipSpace: CGFloat = 0

    init(
        room: Room, hasGitRepo: Bool, members: [Agent], speakerIDs: [UUID], isBusy: Bool, canSynthesize: Bool,
        hasMessages: Bool, memoryCount: Int,
        onQuickReview: @escaping (String) -> Void, onReviewPR: @escaping () -> Void,
        onSynthesize: @escaping () -> Void, onHandOffFixes: @escaping (UUID) -> Void,
        onCompact: @escaping () -> Void, onClear: @escaping () -> Void,
        onMemories: @escaping () -> Void,
        onCopyMarkdown: @escaping () -> Void, onExportMarkdown: @escaping () -> Void,
        onEdit: @escaping () -> Void,
        onEditMember: @escaping (Agent) -> Void
    ) {
        self.roomID = room.id
        self.name = room.name
        self.project = room.projectURL
        self.hasGitRepo = hasGitRepo
        self.members = members
        self.speakerIDs = speakerIDs
        self.isBusy = isBusy
        self.canSynthesize = canSynthesize
        self.hasMessages = hasMessages
        self.memoryCount = memoryCount
        self.onQuickReview = onQuickReview
        self.onReviewPR = onReviewPR
        self.onSynthesize = onSynthesize
        self.onHandOffFixes = onHandOffFixes
        self.onCompact = onCompact
        self.onClear = onClear
        self.onMemories = onMemories
        self.onCopyMarkdown = onCopyMarkdown
        self.onExportMarkdown = onExportMarkdown
        self.onEdit = onEdit
        self.onEditMember = onEditMember
    }

    nonisolated static func == (lhs: RoomHeader, rhs: RoomHeader) -> Bool {
        lhs.roomID == rhs.roomID && lhs.name == rhs.name && lhs.project == rhs.project
            && lhs.hasGitRepo == rhs.hasGitRepo
            && lhs.members == rhs.members && lhs.speakerIDs == rhs.speakerIDs
            && lhs.isBusy == rhs.isBusy && lhs.canSynthesize == rhs.canSynthesize
            && lhs.hasMessages == rhs.hasMessages && lhs.memoryCount == rhs.memoryCount
    }

    var body: some View {
        HStack(spacing: 10) {
            RoomAvatar(members: members, size: 26, speakerIDs: speakerIDs)
            Text(name)
                .font(Theme.title)
                .foregroundStyle(Theme.text)
                .lineLimit(1)
            // Who is in the room and on which brain: the point of a mixed room.
            // With brains when they fit, names alone when they don't. The chips sit over the
            // space left, which takes no size from them, so nothing they do lays the header out.
            Color.clear
                .frame(maxWidth: .infinity, minHeight: 26, maxHeight: 26)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chipSpace = $0 }
                .overlay(alignment: .leading) { chips(fit).animation(Theme.settle, value: speakerIDs) }
                .padding(.trailing, 8)
            RoomProjectMenu(roomID: roomID, current: project)
            RoomReviewMenu(
                hasGitRepo: hasGitRepo,
                canSynthesize: canSynthesize,
                hasMessages: hasMessages,
                memoryCount: memoryCount,
                members: members,
                isBusy: isBusy,
                onReview: onQuickReview,
                onReviewPR: onReviewPR,
                onSynthesize: onSynthesize,
                onHandOffFixes: onHandOffFixes,
                onCompact: onCompact,
                onClear: onClear,
                onCopyMarkdown: onCopyMarkdown,
                onExportMarkdown: onExportMarkdown
            )
            ChromeButton(
                symbol: memoryCount > 0 ? "bookmark.fill" : "bookmark",
                help: memoryCount > 0 ? "Room memories (\(memoryCount) active)" : "Room memories",
                action: onMemories
            )
            ChromeButton(symbol: "slider.horizontal.3", help: "Edit room", action: onEdit)
        }
        .padding(.leading, 22)
        .padding(.trailing, 14)
        .frame(height: Theme.titleBand)
        .background(WindowDragArea())
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.hairline).frame(height: 1)
        }
    }

    private func chips(_ layout: Int) -> some View {
        let shown = layout == 2 ? Array(members.prefix(3)) : members
        let extra = layout == 2 ? Array(members.dropFirst(3)) : []
        return HStack(spacing: layout == 0 ? 4 : 2) {
            ForEach(shown) { member in
                RoomMemberChip(
                    member: member,
                    roomID: roomID,
                    isSpeaking: speakerIDs.contains(member.id),
                    showBrain: layout == 0,
                    reduceMotion: reduceMotion,
                    onEditMember: onEditMember
                )
            }
            if !extra.isEmpty {
                RoomMemberOverflowChip(members: extra, onEditMember: onEditMember)
            }
        }
        .fixedSize()
    }

    /// Which of the three layouts fits: names with brains, names, or the first three names.
    /// Worked out from the text's width, not by laying the three out: ViewThatFits measured them
    /// whenever anything inside changed, and with the speaker's bars moving a room could spend a
    /// whole core there, or never finish laying out at all.
    private var fit: Int {
        let name = Theme.memberNameNS, brain = Theme.smallDetailNS
        func width(_ text: String, _ font: NSFont) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) }
        func chip(_ member: Agent, brain withBrain: Bool) -> CGFloat {
            // Horizontal padding (6pt each side) + 12pt indicator + 5pt gap + name (+ brain) + 4pt + 8pt chevron.
            12 + 12 + 5 + width(member.name, name) + (withBrain ? 5 + width(model.displayModel(for: member), brain) : 0) + 12
        }
        func row(_ shown: [Agent], brain: Bool, spacing: CGFloat) -> CGFloat {
            shown.map { chip($0, brain: brain) }.reduce(0, +) + spacing * CGFloat(max(0, shown.count - 1))
        }
        if row(members, brain: true, spacing: 4) <= chipSpace { return 0 }
        if row(members, brain: false, spacing: 2) <= chipSpace { return 1 }
        return 2
    }
}

/// One interactive member chip in the room header: hover highlight + popover to switch brain or edit.
private struct RoomMemberChip: View {
    @Environment(AppModel.self) private var model
    let member: Agent
    let roomID: UUID
    let isSpeaking: Bool
    let showBrain: Bool
    let reduceMotion: Bool
    let onEditMember: (Agent) -> Void
    @State private var open = false
    @State private var hovering = false

    private var modelLabel: String { model.displayModel(for: member) }

    var body: some View {
        Button {
            open.toggle()
        } label: {
            HStack(spacing: 5) {
                ZStack {
                    if isSpeaking {
                        ActivityBars(tint: Theme.tint(member.tint), moving: !reduceMotion, scale: 0.8)
                            .transition(.opacity)
                    } else {
                        Circle().fill(Theme.tint(member.tint)).frame(width: 6, height: 6)
                            .transition(.opacity)
                    }
                }
                .frame(width: 12, height: 12)
                Text(member.name)
                    .font(Theme.memberName)
                    .foregroundStyle(Theme.tint(member.tint))
                if showBrain {
                    Text(modelLabel)
                        .font(Theme.smallDetail)
                        .foregroundStyle(hovering || open ? Theme.secondary : Theme.tertiary)
                }
                Image(systemName: "chevron.down")
                    .font(Theme.Glyph.menuChevron)
                    .foregroundStyle(hovering || open ? Theme.secondary : Theme.tertiary.opacity(0.75))
            }
            .padding(.horizontal, 6)
            .frame(height: 24)
            .background(
                Theme.hover.shown(when: hovering || open),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .fixedSize()
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .accessibilityLabel("\(member.name) on \(modelLabel)")
        .help("\(member.name) on \(modelLabel). Click to change its brain or edit it")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            RoomMemberPopover(agentID: member.id, roomID: roomID, onEdit: onEditMember) {
                open = false
            }
            .popoverSurface()
        }
    }
}

/// Overflow pill when a narrow room hides members beyond the first three.
private struct RoomMemberOverflowChip: View {
    @Environment(AppModel.self) private var model
    let members: [Agent]
    let onEditMember: (Agent) -> Void
    @State private var hovering = false

    var body: some View {
        Menu {
            ForEach(members) { member in
                Menu("\(member.name) · \(model.displayModel(for: member))") {
                    Button("Edit \(member.name)…") { onEditMember(member) }
                    Button("Open \(member.name)’s Chat") { model.selectedAgentID = member.id }
                }
            }
        } label: {
            Text("+\(members.count)")
                .font(Theme.smallDetail)
                .foregroundStyle(hovering ? Theme.text : Theme.tertiary)
                .padding(.horizontal, 6)
                .frame(height: 24)
                .background(Theme.hover.shown(when: hovering), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(.quiet)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help("More teammates in this room")
    }
}

/// One-click PR and diff review prompts for everyone in a room (local git diffs + GitHub PRs),
/// plus Synthesize & Hand-Off actions once multiple teammates have weighed in.
private struct RoomReviewMenu: View {
    let hasGitRepo: Bool
    let canSynthesize: Bool
    let hasMessages: Bool
    let memoryCount: Int
    let members: [Agent]
    let isBusy: Bool
    let onReview: (String) -> Void
    let onReviewPR: () -> Void
    let onSynthesize: () -> Void
    let onHandOffFixes: (UUID) -> Void
    let onCompact: () -> Void
    let onClear: () -> Void
    let onCopyMarkdown: () -> Void
    let onExportMarkdown: () -> Void
    @State private var hovering = false

    var body: some View {
        Menu {
            if hasGitRepo {
                Button("Review branch vs main") {
                    onReview("Everyone: inspect `read_git` diff `main...HEAD` and review this branch independently. Cite exact files and lines for bugs, edge cases, and simplifications.")
                }
                Button("Review uncommitted changes") {
                    onReview("Everyone: inspect `read_git` status and diff and give an independent code review of the current working tree changes.")
                }
                Button("Architecture & performance audit") {
                    onReview("Everyone: inspect the project structure and recent git log, then share your sharpest architecture and performance improvement ideas independently.")
                }
                Divider()
            }
            Button("Review GitHub PR…") {
                onReviewPR()
            }
            if canSynthesize {
                Divider()
                Button("Synthesize discussion") {
                    onSynthesize()
                }
                if !members.isEmpty {
                    Menu("Hand off fixes to…") {
                        ForEach(members) { member in
                            Button("\(member.name) (\(ModelName.display(member.model)))") {
                                onHandOffFixes(member.id)
                            }
                        }
                    }
                }
            }
            if hasMessages {
                Divider()
                Button("Copy Room as Markdown", action: onCopyMarkdown)
                Button("Export Room…", action: onExportMarkdown)
                Divider()
                Button("Compact Now", action: onCompact)
                Button(
                    memoryCount > 0
                        ? "Clear Conversation (Keeps \(memoryCount) \(memoryCount == 1 ? "Memory" : "Memories"))"
                        : "Clear Conversation",
                    action: onClear
                )
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.triangle.pull")
                    .font(Theme.Glyph.panelRow)
                Text("Review")
                    .font(Theme.smallDetail)
            }
            .foregroundStyle(hovering ? Theme.text : Theme.secondary)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(hovering ? Theme.hover : Theme.raised, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .disabled(isBusy)
        .opacity(isBusy ? 0.45 : 1)
        .fixedSize()
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable(!isBusy)
        .accessibilityLabel("Review and export options")
        .help("Ask every teammate in this room to review a branch or GitHub PR in parallel")
    }
}

/// Loads a GitHub Pull Request by URL, `owner/repo#123`, or `#123` (when attached to a GitHub project)
/// and sends its diff, description, and comments to every teammate in the room in parallel.
struct GitHubPRSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let room: Room
    @State private var input = ""
    @State private var focus = ""
    @State private var loading = false
    @State private var error: String?
    @FocusState private var focusedField: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.triangle.pull")
                    .font(Theme.Glyph.service)
                    .foregroundStyle(Theme.text)
                    .frame(width: 36, height: 36)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Review GitHub PR")
                        .font(Theme.title)
                        .foregroundStyle(Theme.text)
                    Text("Every teammate in \(room.name) inspects the PR diff in parallel.")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 22)
            .padding(.top, 20)
            .padding(.bottom, 10)

            Form {
                Section {
                    TextField(
                        "Pull request",
                        text: $input,
                        prompt: Text(room.projectURL == nil ? "https://github.com/owner/repo/pull/123" : "URL, owner/repo#123, or #123")
                    )
                    .focused($focusedField)
                    TextField(
                        "Focus (optional)",
                        text: $focus,
                        prompt: Text("Security, race conditions, API design…")
                    )
                } footer: {
                    Text("Uses your local `gh` CLI when signed in (works on private repositories) and falls back to the public GitHub API. You can also paste any GitHub PR URL straight into the room.")
                        .formFooter()
                }
                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.danger)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            HStack(spacing: 8) {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(action: submit) {
                    HStack(spacing: 6) {
                        if loading { ProgressView().controlSize(.mini) }
                        Text(loading ? "Loading PR…" : "Review PR")
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(loading || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(16)
        }
        .frame(width: 480, height: 320)
        .sheetSurface()
        .onAppear {
            // Auto-fill when the person already copied a GitHub PR link.
            if input.isEmpty,
               let clip = NSPasteboard.general.string(forType: .string),
               GitHubPR.firstReference(in: clip) != nil {
                input = clip.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            focusedField = true
        }
    }

    private func submit() {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !loading else { return }
        loading = true
        error = nil
        Task {
            do {
                try await model.reviewGitHubPR(trimmed, focus: focus, in: room.id)
                dismiss()
            } catch {
                self.error = error.localizedDescription
                self.loading = false
            }
        }
    }
}

/// Lets the person attach a shared git/code folder to a room right from the room header.
struct RoomProjectMenu: View {
    @Environment(AppModel.self) private var model
    let roomID: UUID
    let current: URL?
    @State private var hovering = false

    var body: some View {
        let recents = ProjectHistory.recents(besides: current, crew: model.agents)
        Menu {
            if !recents.isEmpty {
                Section("Recent") {
                    ForEach(recents, id: \.self) { folder in
                        Button(folder.lastPathComponent) { pick(folder) }
                    }
                }
            }
            Button("Choose Folder…") {
                if let folder = Self.chooseFolder(startingAt: current) { pick(folder) }
            }
            if let current {
                Divider()
                let editors = ExternalEditor.installed
                if !editors.isEmpty {
                    ForEach(editors) { editor in
                        Button("Open in \(editor.name)") { editor.open(current) }
                    }
                    Divider()
                }
                Button("Show \(current.lastPathComponent) in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([current])
                }
                Button("Detach Project") { model.setRoomProject(nil, for: roomID) }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: current == nil ? "folder.badge.plus" : "folder")
                    .font(Theme.Glyph.panelRow)
                if let current {
                    Text(current.lastPathComponent)
                        .font(Theme.smallDetail)
                        .lineLimit(1)
                }
            }
            .foregroundStyle(hovering || current != nil ? Theme.text : Theme.secondary)
            .padding(.horizontal, current == nil ? 7 : 9)
            .frame(height: 26)
            .background(
                (hovering ? Theme.hover : Theme.raised).shown(when: hovering || current != nil),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay {
                if current != nil {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 1)
                }
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .accessibilityLabel(current.map { "Project folder \($0.lastPathComponent)" } ?? "Choose shared project folder")
        .help(current.map { "Shared project: \($0.path). Click to switch." } ?? "Pick a project folder so teammates in this room can read files and git diffs")
    }

    private func pick(_ folder: URL) {
        if let current { ProjectHistory.remember(current) }
        ProjectHistory.remember(folder)
        model.setRoomProject(folder, for: roomID)
    }

    @MainActor
    static func chooseFolder(startingAt current: URL?) -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Choose project folder for room"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = current
        return panel.runModal() == .OK ? panel.url : nil
    }
}
