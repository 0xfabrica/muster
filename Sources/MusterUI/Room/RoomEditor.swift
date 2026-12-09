import MusterCore
import SwiftUI

/// Name and members of a room. The first member is the host.
public struct RoomEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var room: Room

    public init(room: Room) {
        _room = State(initialValue: room)
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                RoomAvatar(members: room.memberIDs.compactMap { model.agent($0) }, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(room.name.isEmpty ? "Unnamed room" : room.name)
                        .font(Theme.title)
                        .foregroundStyle(Theme.text)
                    Text(room.memberIDs.count == 1 ? "1 teammate" : "\(room.memberIDs.count) teammates")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 24)
            .padding(.top, 22)
            .padding(.bottom, 6)

            Form {
                Section {
                    TextField("Name", text: $room.name, prompt: Text("Offsite"))
                }
                Section {
                    HStack {
                        Label {
                            Text(room.projectURL?.lastPathComponent ?? "No shared folder")
                                .foregroundStyle(room.projectURL == nil ? Theme.secondary : Theme.text)
                                .lineLimit(1)
                        } icon: {
                            Image(systemName: "folder")
                                .foregroundStyle(Theme.secondary)
                        }
                        Spacer()
                        if room.project != nil {
                            Button("Remove") { room.project = nil }
                                .buttonStyle(SecondaryButtonStyle())
                        }
                        Button("Choose Folder…") {
                            if let folder = RoomProjectMenu.chooseFolder(startingAt: room.projectURL) {
                                ProjectHistory.remember(folder)
                                room.project = folder.resolvingSymlinksInPath().standardizedFileURL.path
                            }
                        }
                        .buttonStyle(SecondaryButtonStyle())
                    }
                } header: {
                    Text("Code project")
                } footer: {
                    Text("Pick a project folder so every teammate in this room can read files and git diffs directly when reviewing PRs or discussing architecture.")
                        .formFooter()
                }
                Section {
                    ForEach(model.agents) { agent in
                        Toggle(isOn: membership(agent.id)) {
                            HStack(spacing: 10) {
                                AgentAvatar(agent: agent, size: 22, gaze: .zero)
                                Text(agent.name).foregroundStyle(Theme.text)
                                Text(ModelName.display(agent.model))
                                    .font(Theme.rowDetail)
                                    .foregroundStyle(Theme.tertiary)
                                if room.hostID == agent.id {
                                    Text("Host")
                                        .font(Theme.tag)
                                        .foregroundStyle(Theme.secondary)
                                        .padding(.horizontal, 6)
                                        .frame(height: 17)
                                        .background(Theme.raised, in: Capsule())
                                }
                            }
                        }
                    }
                } header: {
                    Text("Members")
                } footer: {
                    Text("The first one you add hosts: they answer when nobody is @mentioned.")
                        .formFooter()
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            HStack(spacing: 8) {
                if model.room(room.id) != nil {
                    Button("Delete Room", role: .destructive) {
                        model.deleteRoom(room.id)
                        dismiss()
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(model.room(room.id) == nil ? "Create" : "Save") {
                    if model.room(room.id) == nil {
                        model.addRoom(name: room.name, memberIDs: room.memberIDs, project: room.project)
                    } else {
                        model.updateRoom(room)
                    }
                    dismiss()
                }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(room.name.trimmingCharacters(in: .whitespaces).isEmpty || room.memberIDs.count < 2)
            }
            .padding(16)
        }
        .frame(width: 480, height: 560)
        .sheetSurface()
        // A sheet sits outside the window's still faces; a form full of blinking ones kept it
        // drawing a fifth of a core while it stood open.
        .environment(\.avatarsStill, true)
    }

    private func membership(_ id: UUID) -> Binding<Bool> {
        Binding(
            get: { room.memberIDs.contains(id) },
            set: { isMember in
                if isMember, !room.memberIDs.contains(id) {
                    room.memberIDs.append(id)
                } else if !isMember {
                    room.memberIDs.removeAll { $0 == id }
                }
            }
        )
    }
}
