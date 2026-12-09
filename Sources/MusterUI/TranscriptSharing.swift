import AppKit
import MusterCore
import UniformTypeIdentifiers

/// Copies or exports a teammate chat or a multi-model room as clean Markdown.
@MainActor
public enum TranscriptSharing {
    public static func copy(_ agent: Agent, from model: AppModel) {
        let markdown = TranscriptExport.markdown(
            for: agent,
            messages: model.messages(for: agent.id),
            userName: model.userName,
            agents: model.agents
        )
        Pasteboard.copy(markdown)
    }

    public static func export(_ agent: Agent, from model: AppModel) {
        let markdown = TranscriptExport.markdown(
            for: agent,
            messages: model.messages(for: agent.id),
            userName: model.userName,
            agents: model.agents
        )
        save(markdown, defaultName: TranscriptExport.suggestedFilename(for: agent.name), title: "Export \(agent.name)’s Conversation")
    }

    public static func copy(_ room: Room, from model: AppModel) {
        let markdown = TranscriptExport.markdown(
            for: room,
            userName: model.userName,
            agents: model.agents
        )
        Pasteboard.copy(markdown)
    }

    public static func export(_ room: Room, from model: AppModel) {
        let markdown = TranscriptExport.markdown(
            for: room,
            userName: model.userName,
            agents: model.agents
        )
        save(markdown, defaultName: TranscriptExport.suggestedFilename(for: room.name), title: "Export \(room.name)")
    }

    private static func save(_ markdown: String, defaultName: String, title: String) {
        let panel = NSSavePanel()
        panel.title = title
        panel.nameFieldStringValue = defaultName
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? markdown.write(to: url, atomically: true, encoding: .utf8)
    }
}
