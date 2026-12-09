import AppKit
import MusterCore
import SwiftUI

/// Folders a teammate worked in lately, newest first, for switching back in one click.
enum ProjectHistory {
    private static let key = "recentProjects"
    private static let limit = 8

    static func remember(_ folder: URL) {
        var paths = UserDefaults.standard.stringArray(forKey: key) ?? []
        paths.removeAll { $0 == folder.path }
        paths.insert(folder.path, at: 0)
        UserDefaults.standard.set(Array(paths.prefix(limit)), forKey: key)
    }

    /// Recent folders and the crew's, that still exist, without `current`.
    @MainActor
    static func recents(besides current: URL?, crew: [Agent]) -> [URL] {
        let paths = (UserDefaults.standard.stringArray(forKey: key) ?? []) + crew.compactMap { $0.projectURL?.path }
        var seen: Set<String> = current.map { [$0.path] } ?? []
        return paths.filter { seen.insert($0).inserted && FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// The other folders beside `folder`, the usual place a person keeps their projects.
    static func siblings(of folder: URL) -> [URL] {
        let parent = folder.deletingLastPathComponent()
        let found = (try? FileManager.default.contentsOfDirectory(
            at: parent, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []
        return found
            .filter { $0.path != folder.path && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .prefix(40)
            .map { $0 }
    }
}

/// Where a teammate works, as a menu: back to a recent folder, over to one beside it, or any
/// other. The same menu sits in the chat header and under the message field.
struct ProjectMenu<Label: View>: View {
    @Environment(AppModel.self) private var model
    let agent: Agent
    @ViewBuilder let label: (_ hovering: Bool) -> Label
    @State private var hovering = false

    var body: some View {
        let current = agent.projectURL
        let recents = ProjectHistory.recents(besides: current, crew: model.agents)
        Menu {
            if !recents.isEmpty {
                Section("Recent") {
                    ForEach(recents, id: \.self) { folder in
                        Button(folder.lastPathComponent) { move(to: folder) }
                    }
                }
            }
            if let current {
                let beside = ProjectHistory.siblings(of: current).filter { !recents.contains($0) }
                if !beside.isEmpty {
                    Menu("In \(current.deletingLastPathComponent().lastPathComponent)") {
                        ForEach(beside, id: \.self) { folder in
                            Button(folder.lastPathComponent) { move(to: folder) }
                        }
                    }
                }
            }
            Button("Choose Folder…") {
                if let folder = ProjectPicker.choose(for: agent) { move(to: folder) }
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
                Button("Use Its Own Workspace") { model.setProject(nil, for: agent.id) }
            }
        } label: {
            label(hovering)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help(current.map { "Works in \($0.path). Click to switch folders." } ?? "Pick a folder for \(agent.name) to work in")
        .onAppear { if let current { ProjectHistory.remember(current) } }
    }

    private func move(to folder: URL) {
        if let current = agent.projectURL { ProjectHistory.remember(current) }
        ProjectHistory.remember(folder)
        model.setProject(folder, for: agent.id)
    }
}
