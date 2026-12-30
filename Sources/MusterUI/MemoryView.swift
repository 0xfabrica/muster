import MusterCore
import SwiftUI

/// What a teammate remembers, and what the whole crew knows. Everything is editable in place.
public struct MemorySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let agent: Agent
    @State private var draft = ""
    /// The sheet opens typing a new memory: focus in an existing one would select it whole,
    /// and the first key pressed would replace it.
    @FocusState private var adding: Bool

    public init(agent: Agent) {
        self.agent = agent
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                AgentAvatar(agent: agent, size: 40, gaze: CGPoint(x: 0.4, y: -0.5))
                VStack(alignment: .leading, spacing: 2) {
                    Text("What \(agent.name) remembers")
                        .font(Theme.title)
                        .foregroundStyle(Theme.text)
                    Text("Saves preferences, decisions and corrections as you work. Stays intact even if you clear the conversation.")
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
                VStack(alignment: .leading, spacing: 18) {
                    MemoryList(
                        title: agent.name,
                        memories: model.memories(of: agent.id),
                        empty: "Nothing yet. Tell \(agent.name) how you like things done."
                    )
                    MemoryList(
                        title: "Whole crew",
                        memories: model.crewMemories,
                        empty: "Facts every teammate should know show up here."
                    )
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 12)
            }

            HStack(spacing: 8) {
                TextField("Add something \(agent.name) should remember", text: $draft)
                    .textFieldStyle(.plain)
                    .font(Theme.body)
                    .focused($adding)
                    .defaultFocus($adding, true)
                    .onSubmit(add)
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Button("Add", action: add)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(16)
        }
        .frame(width: 520, height: 520)
        .sheetSurface()
        .environment(\.avatarsStill, true)
    }

    private func add() {
        model.addMemory(draft, owner: agent.id)
        draft = ""
    }
}

/// What a room remembers across turns, plus what the whole crew knows. Editable in place.
public struct RoomMemorySheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let room: Room
    let members: [Agent]
    @State private var draft = ""
    @FocusState private var adding: Bool

    public init(room: Room, members: [Agent]) {
        self.room = room
        self.members = members
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                RoomAvatar(members: members, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("What \(room.name) remembers")
                        .font(Theme.title)
                        .foregroundStyle(Theme.text)
                    Text("Shared decisions and context for this room. Stays intact even if you clear the conversation.")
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
                VStack(alignment: .leading, spacing: 18) {
                    MemoryList(
                        title: room.name,
                        memories: model.memories(in: room.id),
                        empty: "Nothing saved for this room yet. Teammates can remember room decisions here, or add one below."
                    )
                    MemoryList(
                        title: "Whole crew",
                        memories: model.crewMemories,
                        empty: "Facts every teammate should know show up here."
                    )
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 12)
            }

            HStack(spacing: 8) {
                TextField("Add something \(room.name) should remember", text: $draft)
                    .textFieldStyle(.plain)
                    .font(Theme.body)
                    .focused($adding)
                    .defaultFocus($adding, true)
                    .onSubmit(add)
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Button("Add", action: add)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(16)
        }
        .frame(width: 520, height: 520)
        .sheetSurface()
        .environment(\.avatarsStill, true)
    }

    private func add() {
        model.addMemory(draft, owner: nil, roomID: room.id)
        draft = ""
    }
}

/// The crew's shared memory, in Settings.
struct CrewMemorySettings: View {
    @Environment(AppModel.self) private var model
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Every teammate reads these at the start of each conversation, in chats and rooms.")
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.secondary)
            ScrollView {
                MemoryList(title: nil, memories: model.crewMemories, empty: "Nothing shared yet.")
            }
            TextField("Add something the whole crew should know", text: $draft)
                .textFieldStyle(.plain)
                .font(Theme.body)
                .onSubmit {
                    model.addMemory(draft, owner: nil)
                    draft = ""
                }
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .padding(20)
    }
}

private struct MemoryList: View {
    let title: String?
    let memories: [Memory]
    let empty: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title {
                Text(title)
                    .font(Theme.memoryHeading)
                    .foregroundStyle(Theme.tertiary)
                    .padding(.bottom, 2)
            }
            if memories.isEmpty {
                Text(empty)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.tertiary)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 0) {
                    ForEach(memories) { memory in
                        MemoryRow(memory: memory)
                        if memory.id != memories.last?.id {
                            Rectangle().fill(Theme.hairline).frame(height: 1).padding(.leading, 12)
                        }
                    }
                }
                .background(Theme.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }
}

private struct MemoryRow: View {
    @Environment(AppModel.self) private var model
    let memory: Memory
    @State private var text = ""
    @State private var hovering = false
    @FocusState private var editing: Bool

    var body: some View {
        HStack(spacing: 6) {
            TextField("", text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.body)
                .foregroundStyle(Theme.text)
                .focused($editing)
                .focusEffectDisabled()
                .onSubmit(commit)
                .onChange(of: editing) { _, isEditing in if !isEditing { commit() } }

            // Always laid out, shown on hover: the row never reflows.
            Group {
                if !memory.isShared {
                    IconButton(symbol: "person.2", help: "Share with the whole crew") {
                        var shared = memory
                        shared.ownerID = nil
                        shared.roomID = nil
                        model.updateMemory(shared)
                    }
                }
                IconButton(symbol: "trash", help: "Forget this") { model.deleteMemory(memory.id) }
            }
            .opacity(hovering || editing ? 1 : 0)
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .onAppear { text = memory.text }
        .onChange(of: memory.text) { _, newValue in if !editing { text = newValue } }
    }

    private func commit() {
        // Cleared by accident is not a new memory: the old words come back. Forget is the bin.
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            text = memory.text
            return
        }
        guard text != memory.text else { return }
        var edited = memory
        edited.text = text
        model.updateMemory(edited)
    }
}

/// Small glyph button for row actions: 24 pt visible, 28 pt hit area.
private struct IconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(Theme.Glyph.smallButton)
                .foregroundStyle(Theme.secondary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .help(help)
        .accessibilityLabel(help)
    }
}
