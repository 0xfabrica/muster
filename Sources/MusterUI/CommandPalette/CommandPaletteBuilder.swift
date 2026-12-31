import AppKit
import MusterCore
import SwiftUI

enum PaletteSection: String, CaseIterable {
    case waiting = "Waiting for you"
    case crew = "Crew"
    case actions = "Quick actions"
    case projects = "Recent projects"
    case settings = "Settings"
    case messages = "Messages"
}

enum PaletteVisual {
    case agent(Agent, status: String?)
    case room(Room, members: [Agent])
    case attention(Agent?, symbol: String)
    case symbol(String)
}

@MainActor
struct PaletteEntry: Identifiable {
    let id: String
    let section: PaletteSection
    let title: String
    let subtitle: String
    let keywords: String
    let shortcut: String?
    let visual: PaletteVisual
    let perform: () -> Void
}

@MainActor
struct PaletteCallbacks {
    let onNewTeammate: () -> Void
    let onNewRoom: () -> Void
    let onCreateCodeReviewCrew: () -> Void
    let onReviewGitHubPR: () -> Void
    let onOpenLibrary: (LibraryView.Section) -> Void
    let onOpenSettings: (SettingsView.Tab) -> Void
    let onOpenOnboarding: () -> Void
}

/// Builds and ranks Spotlight-style Command Palette entries once per query change rather than
/// per hover frame.
@MainActor
enum CommandPaletteBuilder {
    static func baseEntries(model: AppModel, callbacks: PaletteCallbacks) -> [PaletteEntry] {
        var all: [PaletteEntry] = []

        // 1. Attention items waiting for the person
        for item in model.attentionItems {
            let agent = model.agent(item.agentID)
            all.append(PaletteEntry(
                id: "attention:\(item.id.uuidString)",
                section: .waiting,
                title: "\(item.title) · \(item.kind.label)",
                subtitle: item.detail,
                keywords: "waiting approval attention decision blocked \(item.title) \(item.kind.label)",
                shortcut: nil,
                visual: .attention(agent, symbol: item.kind.symbol),
                perform: {
                    model.selectedAgentID = item.agentID
                }
            ))
        }

        // 2. Rooms & Teammates
        for room in model.roomList {
            let members = room.memberIDs.compactMap { model.agent($0) }
            let project = room.projectURL?.lastPathComponent
            let subtitle = [project, members.map(\.name).joined(separator: ", ")]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            all.append(PaletteEntry(
                id: "room:\(room.id.uuidString)",
                section: .crew,
                title: room.name,
                subtitle: subtitle,
                keywords: "room code review \(project ?? "") \(members.map(\.name).joined(separator: " "))",
                shortcut: nil,
                visual: .room(room, members: members),
                perform: {
                    model.selectedRoomID = room.id
                }
            ))
        }

        for agent in model.agents {
            let status: String? = model.isWaitingForApproval(agent.id) ? "Waiting"
                : model.isStreaming(agent.id) ? "Working"
                : nil
            let parts = [agent.role, ModelName.display(agent.model)].filter { !$0.isEmpty }
            all.append(PaletteEntry(
                id: "agent:\(agent.id.uuidString)",
                section: .crew,
                title: agent.name,
                subtitle: parts.joined(separator: " · "),
                keywords: "teammate chat \(agent.role) \(agent.model) \(agent.projectURL?.lastPathComponent ?? "")",
                shortcut: nil,
                visual: .agent(agent, status: status),
                perform: {
                    model.selectedAgentID = agent.id
                }
            ))
        }

        // 3. Quick Actions
        all.append(contentsOf: quickActions(model: model, callbacks: callbacks))

        // 4. Recent Projects
        let recents = ProjectHistory.recents(besides: nil, crew: model.agents)
        let primaryEditor = ExternalEditor.installed.first
        for folder in recents.prefix(5) {
            all.append(PaletteEntry(
                id: "project:\(folder.path)",
                section: .projects,
                title: folder.lastPathComponent,
                subtitle: primaryEditor.map { "Open in \($0.name) · \(folder.path)" } ?? folder.path,
                keywords: "project folder repo open cursor vscode zed xcode \(folder.path)",
                shortcut: nil,
                visual: .symbol("folder"),
                perform: {
                    if let editor = primaryEditor {
                        editor.open(folder)
                    } else {
                        NSWorkspace.shared.activateFileViewerSelecting([folder])
                    }
                }
            ))
        }

        // 5. Settings Pages
        let settingsPages: [(SettingsView.Tab, String, String, String)] = [
            (.brains, "Settings · Brains", "API keys, ChatGPT plan, Claude Code, Codex, OpenCode", "brains keys api openai anthropic gemini deepseek chatgpt claude codex"),
            (.usage, "Settings · Usage", "Token counts, cache hit rate, plan limits and breakdown", "usage tokens cost cache spend"),
            (.daytona, "Settings · Cloud computers", "Daytona API key, Linux and macOS cloud computers", "daytona cloud computer macos linux"),
            (.connectors, "Settings · Connectors", "Manage MCP servers and sign-ins", "connectors mcp sign in"),
            (.vault, "Settings · Vault", "Saved logins, cards and addresses in Keychain", "vault passwords logins cards keychain"),
            (.general, "Settings · General", "Appearance, voice, menu bar icon and notch", "general theme dark light voice speech appearance"),
            (.profile, "Settings · Profile", "Your name, about you and activity year", "profile activity streak"),
            (.storage, "Settings · Storage", "Disk usage, checkpoints, spill files and backups", "storage disk space clear"),
            (.google, "Settings · Google", "Gmail, Calendar, Drive, Docs and Sheets accounts", "google gmail calendar drive"),
            (.mail, "Settings · Mail", "Outgoing SMTP mailboxes", "mail smtp email"),
            (.macApps, "Settings · Mac apps", "Calendar, Reminders, Contacts and Other apps", "mac apps computer use accessibility"),
            (.chatApps, "Settings · Chat apps", "Message teammates from Telegram or Slack", "telegram slack chat apps pair"),
            (.memory, "Settings · Memory", "Shared facts remembered by the crew", "memory facts"),
        ]
        for (tab, title, subtitle, keywords) in settingsPages {
            all.append(PaletteEntry(
                id: "settings:\(tab.rawValue)",
                section: .settings,
                title: title,
                subtitle: subtitle,
                keywords: keywords,
                shortcut: tab == .general ? "⌘," : nil,
                visual: .symbol("gearshape"),
                perform: { callbacks.onOpenSettings(tab) }
            ))
        }

        return all
    }

    static func filter(base: [PaletteEntry], query: String, model: AppModel) -> [PaletteEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else {
            // At rest: keep it crisp — Waiting, Crew, top Quick Actions, and recent projects.
            return base.filter { $0.section != .settings && $0.section != .messages }
        }
        var ranked = base
            .compactMap { entry -> (PaletteEntry, Int)? in
                guard let score = CommandSearch.score(
                    query: needle, title: entry.title, subtitle: entry.subtitle, keywords: entry.keywords
                ) else { return nil }
                return (entry, score)
            }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
        // Full-text message jump across every chat and room once at least 2 characters are typed.
        if needle.count >= 2 {
            ranked += matchingMessages(for: needle, model: model)
        }
        return ranked
    }

    static func grouped(entries: [PaletteEntry], query: String) -> [(section: PaletteSection, items: [PaletteEntry])] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !needle.isEmpty {
            // While searching, show highest-ranked matches in one clean relevance-sorted stream.
            return entries.isEmpty ? [] : [(.actions, entries)]
        }
        return PaletteSection.allCases.compactMap { section in
            let items = entries.filter { $0.section == section }
            return items.isEmpty ? nil : (section, items)
        }
    }

    // MARK: - Helpers

    private static func quickActions(model: AppModel, callbacks: PaletteCallbacks) -> [PaletteEntry] {
        var actions: [PaletteEntry] = []

        if let agentID = model.selectedAgentID, let pending = model.pendingApproval(in: agentID),
           let agent = model.agent(agentID) {
            actions.append(PaletteEntry(
                id: "action:approve-pending",
                section: .actions,
                title: "\(pending.approveLabel) · \(agent.name)",
                subtitle: pending.subject,
                keywords: "approve allow run pass yes ok pending",
                shortcut: "⌥⌘↩",
                visual: .symbol("checkmark.circle"),
                perform: { model.answerApproval(pending.messageID, of: agentID, approve: true) }
            ))
            actions.append(PaletteEntry(
                id: "action:deny-pending",
                section: .actions,
                title: "\(pending.denyLabel) · \(agent.name)",
                subtitle: pending.subject,
                keywords: "deny reject decline keep no pending",
                shortcut: "⌥⌘⌫",
                visual: .symbol("xmark.circle"),
                perform: { model.answerApproval(pending.messageID, of: agentID, approve: false) }
            ))
        }
        if let roomID = model.selectedRoomID, let room = model.room(roomID), model.canSynthesizeRoom(roomID) {
            actions.append(PaletteEntry(
                id: "action:synthesize-room",
                section: .actions,
                title: "Synthesize \(room.name)",
                subtitle: "Consolidate agreements, disagreements and prioritized fixes",
                keywords: "synthesize summarize verdict consensus room fixes",
                shortcut: nil,
                visual: .symbol("sparkles.rectangle.stack"),
                perform: { model.synthesizeRoom(roomID) }
            ))
        }
        if let roomID = model.selectedRoomID, let room = model.room(roomID), !room.messages.isEmpty {
            actions.append(PaletteEntry(
                id: "action:copy-room-md",
                section: .actions,
                title: "Copy \(room.name) as Markdown",
                subtitle: "Copy this room transcript to the clipboard",
                keywords: "copy markdown transcript export share room",
                shortcut: nil,
                visual: .symbol("doc.on.doc"),
                perform: { TranscriptSharing.copy(room, from: model) }
            ))
            actions.append(PaletteEntry(
                id: "action:export-room-md",
                section: .actions,
                title: "Export \(room.name)…",
                subtitle: "Save this room transcript as a Markdown file",
                keywords: "export save markdown transcript file room",
                shortcut: nil,
                visual: .symbol("square.and.arrow.up"),
                perform: { TranscriptSharing.export(room, from: model) }
            ))
        } else if let agentID = model.selectedAgentID, let agent = model.agent(agentID), !model.messages(for: agentID).isEmpty {
            actions.append(PaletteEntry(
                id: "action:copy-chat-md",
                section: .actions,
                title: "Copy \(agent.name)’s Conversation",
                subtitle: "Copy this chat transcript as Markdown",
                keywords: "copy markdown transcript export share chat",
                shortcut: nil,
                visual: .symbol("doc.on.doc"),
                perform: { TranscriptSharing.copy(agent, from: model) }
            ))
            actions.append(PaletteEntry(
                id: "action:export-chat-md",
                section: .actions,
                title: "Export \(agent.name)’s Conversation…",
                subtitle: "Save this chat transcript as a Markdown file",
                keywords: "export save markdown transcript file chat",
                shortcut: nil,
                visual: .symbol("square.and.arrow.up"),
                perform: { TranscriptSharing.export(agent, from: model) }
            ))
        }
        actions.append(PaletteEntry(
            id: "action:find-in-conversation",
            section: .actions,
            title: "Find in Conversation…",
            subtitle: "Search and step through every match in the current chat or room",
            keywords: "find search conversation text ctrl f cmd f",
            shortcut: "⌘F",
            visual: .symbol("magnifyingglass"),
            perform: { NotificationCenter.default.post(name: .musterFindInConversation, object: nil) }
        ))
        if model.workingCount > 0 {
            let count = model.workingCount
            actions.append(PaletteEntry(
                id: "action:stop-all",
                section: .actions,
                title: count == 1 ? "Stop Working Teammate" : "Stop All Working (\(count))",
                subtitle: "Cancel every active reply and background room run",
                keywords: "stop cancel abort halt all working busy",
                shortcut: "⌥⌘.",
                visual: .symbol("stop.circle"),
                perform: { model.stopAllWorking() }
            ))
        }
        if model.hasGloballyPausedRoutines {
            let count = model.globallyPausedRoutineIDs.count
            actions.append(PaletteEntry(
                id: "action:resume-routines",
                section: .actions,
                title: "Resume Paused Routines (\(count))",
                subtitle: "Re-enable the routines paused earlier",
                keywords: "routines resume unpause schedule enable",
                shortcut: nil,
                visual: .symbol("play.circle"),
                perform: { _ = model.resumePausedRoutines() }
            ))
        } else if model.enabledRoutineCount > 0 {
            let count = model.enabledRoutineCount
            actions.append(PaletteEntry(
                id: "action:pause-routines",
                section: .actions,
                title: "Pause All Routines (\(count))",
                subtitle: "Temporarily pause scheduled runs across the crew",
                keywords: "routines pause silence stop schedule",
                shortcut: nil,
                visual: .symbol("pause.circle"),
                perform: { _ = model.pauseAllRoutines() }
            ))
        }
        actions.append(PaletteEntry(
            id: "action:review-pr",
            section: .actions,
            title: "Review GitHub PR…",
            subtitle: "Load a pull request URL or #number into a Code Room",
            keywords: "github pull request pr diff code review",
            shortcut: nil,
            visual: .symbol("arrow.triangle.pull"),
            perform: callbacks.onReviewGitHubPR
        ))
        actions.append(PaletteEntry(
            id: "action:code-review-crew",
            section: .actions,
            title: "Create Code Review Crew",
            subtitle: "Architect, Reviewer and Security in a parallel Code Room",
            keywords: "code review crew pack multi model parallel room",
            shortcut: nil,
            visual: .symbol("person.3"),
            perform: callbacks.onCreateCodeReviewCrew
        ))
        actions.append(PaletteEntry(
            id: "action:new-teammate",
            section: .actions,
            title: "New Teammate",
            subtitle: "Add a teammate with its own brain and instructions",
            keywords: "add create teammate",
            shortcut: "⇧⌘N",
            visual: .symbol("person.badge.plus"),
            perform: callbacks.onNewTeammate
        ))
        actions.append(PaletteEntry(
            id: "action:new-room",
            section: .actions,
            title: "New Room",
            subtitle: "Start a multi-model room with several teammates",
            keywords: "add create room group code",
            shortcut: "⌥⌘N",
            visual: .symbol("bubble.left.and.bubble.right"),
            perform: callbacks.onNewRoom
        ))
        actions.append(PaletteEntry(
            id: "action:library-connectors",
            section: .actions,
            title: "Library · Connectors",
            subtitle: "GitHub, Notion, Linear, Stripe, Supabase and MCP servers",
            keywords: "connectors mcp apps github notion linear stripe",
            shortcut: "⇧⌘K",
            visual: .symbol("puzzlepiece.extension"),
            perform: { callbacks.onOpenLibrary(.connectors) }
        ))
        actions.append(PaletteEntry(
            id: "action:library-skills",
            section: .actions,
            title: "Library · Skills",
            subtitle: "Reusable instructions your crew loads on demand",
            keywords: "skills instructions library",
            shortcut: "⇧⌘L",
            visual: .symbol("sparkles"),
            perform: { callbacks.onOpenLibrary(.skills) }
        ))
        actions.append(PaletteEntry(
            id: "action:library-templates",
            section: .actions,
            title: "Library · Teammate Templates",
            subtitle: "Ready-made teammates and starter crews",
            keywords: "templates library ready made teammates",
            shortcut: nil,
            visual: .symbol("square.grid.2x2"),
            perform: { callbacks.onOpenLibrary(.teammates) }
        ))
        actions.append(PaletteEntry(
            id: "action:setup-guide",
            section: .actions,
            title: "Setup Guide…",
            subtitle: "Reopen the 3-step crew setup walkthrough",
            keywords: "onboarding setup welcome guide walkthrough",
            shortcut: nil,
            visual: .symbol("wand.and.stars"),
            perform: callbacks.onOpenOnboarding
        ))
        actions.append(PaletteEntry(
            id: "action:toggle-panel",
            section: .actions,
            title: "Toggle Teammate Panel",
            subtitle: "Show or hide routines, files, computer and settings beside chat",
            keywords: "panel inspector sidebar toggle",
            shortcut: nil,
            visual: .symbol("sidebar.right"),
            perform: {
                let key = "showsTeammatePanel"
                let current = UserDefaults.standard.object(forKey: key) as? Bool ?? false
                UserDefaults.standard.set(!current, forKey: key)
            }
        ))

        return actions
    }

    private static func matchingMessages(for needle: String, model: AppModel) -> [PaletteEntry] {
        struct Hit {
            let date: Date
            let entry: PaletteEntry
        }
        var hits: [Hit] = []
        let normalizedNeedle = needle.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))

        func snippet(in text: String) -> String {
            let compact = text.replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let range = compact.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) {
                let start = compact.index(range.lowerBound, offsetBy: -24, limitedBy: compact.startIndex) ?? compact.startIndex
                let end = compact.index(range.upperBound, offsetBy: 68, limitedBy: compact.endIndex) ?? compact.endIndex
                let prefix = start > compact.startIndex ? "…" : ""
                let suffix = end < compact.endIndex ? "…" : ""
                return prefix + String(compact[start..<end]) + suffix
            }
            return String(compact.prefix(90))
        }

        for agent in model.agents where !agent.isHidden {
            let msgs = model.messages(for: agent.id)
            for message in msgs.reversed() where !message.isError && !message.content.isEmpty {
                let norm = message.content.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                guard norm.contains(normalizedNeedle) else { continue }
                let msgID = message.id
                let agentID = agent.id
                let who = message.role == .user ? model.userName : agent.name
                hits.append(Hit(date: message.createdAt, entry: PaletteEntry(
                    id: "msg:\(msgID.uuidString)",
                    section: .messages,
                    title: who == agent.name ? agent.name : "\(agent.name) · \(who)",
                    subtitle: snippet(in: message.content),
                    keywords: "",
                    shortcut: nil,
                    visual: .agent(agent, status: nil),
                    perform: {
                        model.selectedAgentID = agentID
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            NotificationCenter.default.post(
                                name: .musterRevealMessage, object: nil,
                                userInfo: ["agentID": agentID, "messageID": msgID]
                            )
                        }
                    }
                )))
                break
            }
        }

        for room in model.rooms {
            let members = room.memberIDs.compactMap { model.agent($0) }
            for message in room.messages.reversed() where !message.isError && !message.content.isEmpty {
                let norm = message.content.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                guard norm.contains(normalizedNeedle) else { continue }
                let msgID = message.id
                let roomID = room.id
                let who = message.author.flatMap { model.agent($0)?.name } ?? model.userName
                hits.append(Hit(date: message.createdAt, entry: PaletteEntry(
                    id: "rmsg:\(msgID.uuidString)",
                    section: .messages,
                    title: "\(room.name) · \(who)",
                    subtitle: snippet(in: message.content),
                    keywords: "",
                    shortcut: nil,
                    visual: .room(room, members: members),
                    perform: {
                        model.selectedRoomID = roomID
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            NotificationCenter.default.post(
                                name: .musterRevealMessage, object: nil,
                                userInfo: ["roomID": roomID, "messageID": msgID]
                            )
                        }
                    }
                )))
                break
            }
        }

        return hits.sorted { $0.date > $1.date }.prefix(6).map(\.entry)
    }
}
