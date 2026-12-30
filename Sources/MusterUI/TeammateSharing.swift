import AppKit
import MusterCore
import UniformTypeIdentifiers

/// The save and open panels for sharing a teammate as a file.
@MainActor
public enum TeammateSharing {
    private static var type: UTType {
        UTType(filenameExtension: TeammateFile.fileExtension, conformingTo: .json) ?? .json
    }

    public static func export(_ agent: Agent, from model: AppModel) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = "\(agent.name).\(TeammateFile.fileExtension)"
        panel.message = "Its instructions, skills, routines and the connectors it expects. No keys, memories or conversations."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.exportTeammate(agent.id).write(to: url, options: .atomic)
        } catch {
            show("Couldn’t export \(agent.name)", error.localizedDescription)
        }
    }

    private static var crewType: UTType {
        UTType(filenameExtension: CrewFile.fileExtension, conformingTo: .json) ?? .json
    }

    /// Asks for something the import sheet can read: a file, or a folder of agents.
    static func chooseImport() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [crewType, type, .json, UTType(filenameExtension: "md") ?? .plainText]
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose a crew or teammate file, a Markdown agent, or a folder of agents."
        return panel.runModal() == .OK ? panel.url : nil
    }

    public static func exportCrew(from model: AppModel) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [crewType]
        panel.nameFieldStringValue = "Crew.\(CrewFile.fileExtension)"
        panel.message = "Every teammate with its instructions, skills and routines, and the rooms they share. No keys, memories or conversations."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try model.exportCrew().write(to: url, options: .atomic)
        } catch {
            show("Couldn’t export the crew", error.localizedDescription)
        }
    }

    private static func show(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }
}
