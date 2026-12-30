import MusterCore
import SwiftUI

/// The + in the title band: a teammate, a room or a folder, or teammates from elsewhere and the
/// crew out to another Mac (also in the File menu).
struct NewMenu: View {
    @Environment(AppModel.self) private var model
    let onNewTeammate: () -> Void
    let onNewRoom: () -> Void
    let onNewFolder: () -> Void
    @State private var hovering = false

    var body: some View {
        Menu {
            Button("New Teammate", action: onNewTeammate)
            Button("New Room", action: onNewRoom)
            Divider()
            Button("New Folder", action: onNewFolder)
            Divider()
            Button("Import Teammates…") { model.importingCrew = true }
            Button("Export Crew…") { TeammateSharing.exportCrew(from: model) }
        } label: {
            Image(systemName: "plus")
                .font(Theme.Glyph.menuButton)
                .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                .frame(width: Theme.Header.tool, height: Theme.Header.tool)
                .background(hovering ? Theme.Conversation.buttonFill : Theme.composer, in: Circle())
                .overlay { Circle().strokeBorder(Theme.hairlineStrong) }
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.quiet)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .help("New teammate, room or folder")
        .accessibilityLabel("New teammate, room or folder")
    }
}

/// "Move to" in a row's menu: any folder, a new one, or out of the one it is in.
struct MoveToMenu: View {
    @Environment(AppModel.self) private var model
    let memberID: UUID
    /// A folder made here opens with its name ready to type.
    let onNewFolder: (UUID) -> Void

    var body: some View {
        let current = model.folder(containing: memberID)
        // Where it lives without a folder, named like its section in the sidebar.
        let home = model.room(memberID) == nil ? "Teammates" : "Rooms"
        Menu("Move to", systemImage: "folder") {
            Toggle(isOn: Binding(get: { current == nil }, set: { _ in model.move(memberID, to: nil) })) {
                Label(home, systemImage: model.room(memberID) == nil ? "person.2" : "bubble.left.and.bubble.right")
            }
            .disabled(current == nil)
            if !model.folders.isEmpty { Divider() }
            ForEach(model.folders) { folder in
                Toggle(isOn: Binding(get: { folder.id == current?.id }, set: { _ in model.move(memberID, to: folder.id) })) {
                    Label(folder.name, systemImage: "folder")
                }
                .disabled(folder.id == current?.id)
            }
            Divider()
            Button("New Folder", systemImage: "folder.badge.plus") { onNewFolder(model.addFolder(with: memberID).id) }
        }
    }
}

/// A folder's heading: its name, and a chevron that folds it. Rows dropped on it are filed in it.
struct FolderHeader: View {
    @Environment(AppModel.self) private var model
    let folder: Folder
    let isOpen: Bool
    @Binding var renaming: UUID?
    @State private var hovering = false
    @State private var targeted = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    private var isRenaming: Bool { renaming == folder.id }

    var body: some View {
        HStack(spacing: 6) {
            if isRenaming {
                TextField("Folder name", text: $draft)
                    .textFieldStyle(.plain)
                    .font(Theme.folderTitle)
                    .foregroundStyle(Theme.text)
                    .focused($focused)
                    .focusEffectDisabled()
                    .onSubmit(commit)
                    .onExitCommand { renaming = nil }
                    .onAppear {
                        draft = folder.name
                        focused = true
                    }
                    .onChange(of: focused) { _, now in if !now { commit() } }
            } else {
                Text(folder.name)
                    .font(Theme.folderTitle)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            // Always laid out, so hovering never shifts the name.
            Text("\(folder.memberIDs.count)")
                .font(Theme.meta)
                .foregroundStyle(Theme.tertiary)
                .opacity(isOpen ? 0 : 1)
            Image(systemName: "chevron.right")
                .font(Theme.Glyph.rowChevron)
                .foregroundStyle(Theme.tertiary)
                .rotationEffect(.degrees(isOpen ? 90 : 0))
                .opacity(hovering || !isOpen ? 1 : 0)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(
            Theme.selected.shown(when: targeted),
            in: RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous)
        )
        .contentShape(Rectangle())
        .onTapGesture { if !isRenaming { model.toggleFolder(folder.id) } }
        .clickable()
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .animation(Theme.quick, value: targeted)
        .animation(Theme.settle, value: isOpen)
        .dropDestination(for: String.self) { items, _ in
            let ids = items.compactMap(UUID.init(uuidString:))
            ids.forEach { model.move($0, to: folder.id) }
            return !ids.isEmpty
        } isTargeted: { targeted = $0 }
        .contextMenu {
            Button("Rename…", systemImage: "pencil") { renaming = folder.id }
            Divider()
            Button("Delete Folder", systemImage: "trash") { model.deleteFolder(folder.id) }
        }
        .help(isOpen ? "Fold \(folder.name)" : "Open \(folder.name)")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityAction(named: isOpen ? "Fold" : "Open") { model.toggleFolder(folder.id) }
    }

    private func commit() {
        guard isRenaming else { return }
        model.renameFolder(folder.id, to: draft)
        renaming = nil
    }
}
