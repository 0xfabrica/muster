import AppKit
import MusterCore
import SwiftUI

struct SkillsPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.flatSurfaces) private var flatSurfaces
    let query: String
    let onUse: () -> Void

    private var destination: ComposerPlace? {
        model.selectedRoomID.map(ComposerPlace.room) ?? model.selectedAgentID.map(ComposerPlace.chat)
    }

    @State private var editing: Skill?
    @State private var justInstalled: String?
    @State private var problem: String?
    /// Discovered skill folders loaded once off the main thread rather than rescanned on every keystroke.
    @State private var discovered: [Skill] = []

    /// Skill folders other tools keep in the person's home, offered for import.
    private nonisolated static func scanMacSkills(installedIDs: Set<String>) -> [Skill] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var seen = Set<String>()
        return [".claude/skills", ".agents/skills", ".codex/skills"]
            .flatMap { SkillLibrary(root: home.appendingPathComponent($0)).list() }
            .filter { !installedIDs.contains(SkillLibrary.folderName($0.name)) }
            .filter { seen.insert($0.name).inserted }
    }

    private func matches(_ skill: Skill) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return needle.isEmpty || skill.name.localizedCaseInsensitiveContains(needle)
            || skill.summary.localizedCaseInsensitiveContains(needle)
    }

    private func matchesTemplate(_ template: SkillTemplate) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return needle.isEmpty || template.name.localizedCaseInsensitiveContains(needle)
            || template.summary.localizedCaseInsensitiveContains(needle)
            || template.category.localizedCaseInsensitiveContains(needle)
    }

    var body: some View {
        let installed = model.skills.filter(matches)
        let installedIDs = Set(model.skills.map(\.id))
        let starters = SkillCatalog.templates.filter { !installedIDs.contains($0.id) && matchesTemplate($0) }
        let pool = discovered.isEmpty && flatSurfaces ? Self.scanMacSkills(installedIDs: installedIDs) : discovered
        let others = pool.filter(matches)
        TileGrid {
            if !installed.isEmpty {
                GridSection("Installed") {
                    ForEach(installed) { skill in
                        HStack(spacing: Theme.actionGap) {
                            Button { editing = skill } label: {
                                Tile(title: skill.name) {
                                    ConnectorIcon(brand: nil, symbol: SkillCatalog.template(id: skill.id)?.symbol ?? "sparkles")
                                } detail: {
                                    Text(skill.summary)
                                        .font(Theme.rowDetail)
                                        .foregroundStyle(Theme.secondary)
                                        .lineLimit(1)
                                } trailing: {
                                    Image(systemName: "slider.horizontal.3")
                                        .font(Theme.Glyph.menuButton)
                                        .foregroundStyle(Theme.secondary)
                                }
                            }
                            .buttonStyle(PressableStyle())
                            .clickable()
                            .help("Edit " + skill.name + " · " + usedBy(model.teammates(usingSkill: skill.id)))
                            if let destination {
                                let added = model[composer: destination].chips.contains { $0.reference == .skill(skill.id) }
                                Button(added ? "Added" : "Use") {
                                    model[composer: destination].includeSkill(skill.suggestion)
                                    onUse()
                                }
                                .buttonStyle(.pill)
                                .help("Use " + skill.name + " in this message")
                            }
                        }
                    }
                }
            }

            if !starters.isEmpty {
                GridSection("Starter skills") {
                    ForEach(starters) { template in
                        Button { install(template) } label: {
                            Tile(title: template.name) {
                                ConnectorIcon(brand: nil, symbol: template.symbol)
                            } detail: {
                                Text(template.summary)
                                    .font(Theme.rowDetail)
                                    .foregroundStyle(Theme.secondary)
                                    .lineLimit(1)
                            } trailing: {
                                PillLabel(text: "Add")
                            }
                        }
                        .buttonStyle(PressableStyle())
                        .clickable()
                        .help(template.summary)
                    }
                }
            }

            GridSection("Add a skill") {
                Button(action: choose) {
                    Tile(title: "From a folder…") {
                        ConnectorIcon(brand: nil, symbol: "folder.badge.plus")
                    } detail: {
                        Text("Any folder with a SKILL.md")
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                    } trailing: {
                        PillLabel(text: "Choose")
                    }
                }
                .buttonStyle(PressableStyle())
                .clickable()
            }

            if !others.isEmpty {
                GridSection("Found on this Mac") {
                    ForEach(others) { skill in
                        Button { install(skill.folder) } label: {
                            Tile(title: skill.name) {
                                ConnectorIcon(brand: nil, symbol: "book")
                            } detail: {
                                Text(skill.summary)
                                    .font(Theme.rowDetail)
                                    .foregroundStyle(Theme.secondary)
                                    .lineLimit(1)
                            } trailing: {
                                PillLabel(text: "Add")
                            }
                        }
                        .buttonStyle(PressableStyle())
                        .clickable()
                        .help(skill.summary)
                    }
                }
            }

            // Always one line tall, so the grid never jumps when an import fails.
            Text(problem ?? "Skills are copied into Muster's own folder; the originals stay where they are.")
                .font(Theme.rowDetail)
                .foregroundStyle(problem == nil ? Theme.tertiary : Theme.danger)
                .frame(height: 18)
        }
        .task(id: model.skills.map(\.id)) {
            let installedIDs = Set(model.skills.map(\.id))
            let scanned = await Task.detached(priority: .utility) {
                Self.scanMacSkills(installedIDs: installedIDs)
            }.value
            guard !Task.isCancelled else { return }
            discovered = scanned
        }
        .sheet(item: $editing) { skill in
            SkillSheet(skill: skill, isNew: skill.id == justInstalled)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Skill"
        panel.message = "Choose a folder that has a SKILL.md."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        install(url)
    }

    private func install(_ folder: URL) {
        do {
            let skill = try model.installSkill(from: folder)
            justInstalled = skill.id
            editing = skill
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    private func install(_ template: SkillTemplate) {
        do {
            let skill = try model.installSkill(template)
            justInstalled = skill.id
            editing = skill
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// One skill: what it is for, who may use it, and a way to remove it.
private struct SkillSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let skill: Skill
    /// Just installed: it starts with the teammate the person is talking to.
    let isNew: Bool
    @State private var users: Set<UUID> = []

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                ConnectorIcon(brand: nil, symbol: "book.closed")
                VStack(alignment: .leading, spacing: 4) {
                    Text(skill.name)
                        .font(Theme.title)
                        .foregroundStyle(Theme.text)
                    Text(skill.summary)
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(4)
                }
                Spacer(minLength: 0)
            }
            .padding(20)

            Form {
                Section {
                    ForEach(model.agents) { agent in
                        Toggle(isOn: Binding(
                            get: { users.contains(agent.id) },
                            set: { isOn in if isOn { users.insert(agent.id) } else { users.remove(agent.id) } }
                        )) {
                            HStack(spacing: 10) {
                                AgentAvatar(agent: agent, size: 22, gaze: .zero)
                                Text(agent.name)
                                    .font(Theme.rowTitle)
                                    .foregroundStyle(Theme.text)
                            }
                        }
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                } header: {
                    Text("Teammates")
                } footer: {
                    Text("They see its name and description, and load the rest only when a task calls for it.")
                        .formFooter()
                }
                Section("Files") {
                    ForEach(model.skillLibrary.files(in: skill).prefix(12), id: \.self) { file in
                        Text(file)
                            .font(Theme.codeLine)
                            .foregroundStyle(Theme.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            HStack(spacing: 8) {
                Button("Remove…", role: .destructive) {
                    Removal.skill(skill, from: model) { dismiss() }.ask()
                }
                .buttonStyle(SecondaryButtonStyle())
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([skill.folder]) }
                    .buttonStyle(SecondaryButtonStyle())
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    model.setTeammates(users, usingSkill: skill.id)
                    dismiss()
                }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 520, height: 600)
        .sheetSurface()
        .environment(\.avatarsStill, true)
        .onAppear {
            users = Set(model.teammates(usingSkill: skill.id).map(\.id))
            if isNew, users.isEmpty, let selected = model.selectedAgentID { users = [selected] }
        }
    }
}

// MARK: - Teammates
