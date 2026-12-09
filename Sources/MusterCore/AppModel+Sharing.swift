import Foundation

/// A teammate or the whole crew as a file, and the preview before importing one (ADR 0027, ADR
/// 0048).
extension AppModel {
    // MARK: Sharing teammates

    /// The teammate as a file: everything another Mac needs to rebuild it, and nothing private.
    public func exportTeammate(_ id: UUID) throws -> Data {
        try teammateFile(for: id).encoded()
    }

    /// The whole crew as one file: every teammate, and the rooms they share (ADR 0048).
    public func exportCrew() throws -> Data {
        let agents = rest.agents
        let rooms = rest.rooms.compactMap { room -> CrewFile.RoomCopy? in
            let members = room.memberIDs.compactMap { id in agents.firstIndex { $0.id == id } }
            return members.count < 2 ? nil : CrewFile.RoomCopy(name: room.name, members: members)
        }
        return try CrewFile(teammates: agents.map { try teammateFile(for: $0.id) }, rooms: rooms).encoded()
    }

    private func teammateFile(for id: UUID) throws -> TeammateFile {
        guard let agent = agent(id) else { throw ShareError.unreadable }
        let manager = FileManager.default
        let skills = skills(of: agent).map { skill in
            var files: [String: Data] = [:]
            for path in skillLibrary.files(in: skill) {
                let file = skill.folder.appendingPathComponent(path)
                // Links stay behind, as on install.
                guard (try? file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true,
                      let data = manager.contents(atPath: file.path) else { continue }
                files[path] = data
            }
            return TeammateFile.SkillCopy(id: skill.id, files: files)
        }
        return TeammateFile(
            format: TeammateFile.currentFormat,
            name: agent.name, role: agent.role, instructions: agent.instructions,
            tint: agent.tint, look: agent.look, customLook: agent.customLook,
            brain: provider(agent.providerID).map { TeammateFile.Brain(provider: $0.name, model: agent.model) },
            skills: skills,
            routines: rest.routines.filter { $0.agentID == id }.map {
                TeammateFile.RoutineCopy(title: $0.title, instructions: $0.instructions, schedule: $0.schedule, aloud: $0.aloud)
            },
            connectors: agent.connectors.compactMap { granted in
                rest.connectors.first { $0.id == granted.connectorID }
                    .map { TeammateFile.ConnectorNeed(templateID: $0.templateID, name: $0.name) }
            }
        )
    }

    /// Adds a teammate from a file someone shared, and opens its chat.
    @discardableResult
    public func importTeammate(_ data: Data) throws -> ImportedTeammate {
        let file = try TeammateFile.decode(data)
        let imported = try add(file, as: freeName(file.name, among: Set(rest.agents.map(\.name))))
        selectedAgentID = imported.agent.id
        save()
        return imported
    }

    /// What importing from `url` would bring, before anything changes: each teammate with the
    /// name it would take and the connectors this Mac lacks for it.
    public func previewCrew(at url: URL) throws -> CrewPreview {
        let found = try CrewSource.read(url)
        var taken = Set(rest.agents.map(\.name))
        let items = found.teammates.enumerated().map { index, teammate in
            let name = freeName(teammate.name, among: taken)
            taken.insert(name)
            return CrewPreview.Item(
                id: index, teammate: teammate, name: name,
                missingConnectors: teammate.connectors.filter { localConnector(for: $0) == nil }.map(\.name)
            )
        }
        return CrewPreview(source: found.source, items: items, rooms: found.rooms)
    }


    /// Adds the picked teammates of a preview, and each room whose members all came along.
    @discardableResult
    public func importCrew(_ preview: CrewPreview, picked: Set<Int>) throws -> [ImportedTeammate] {
        var added: [Int: ImportedTeammate] = [:]
        for item in preview.items where picked.contains(item.id) {
            added[item.id] = try add(item.teammate, as: freeName(item.name, among: Set(rest.agents.map(\.name))))
        }
        for room in preview.rooms {
            let members = room.members.compactMap { added[$0]?.agent.id }
            guard members.count == room.members.count, members.count >= 2 else { continue }
            state.rooms.append(Room(name: room.name, memberIDs: members))
        }
        let result = preview.items.compactMap { added[$0.id] }
        if let first = result.first { selectedAgentID = first.agent.id }
        save()
        return result
    }

    /// `wanted`, or with a number after it when the crew already has that name.
    private func freeName(_ wanted: String, among taken: Set<String>) -> String {
        var name = wanted
        var copy = 2
        while taken.contains(name) {
            name = "\(wanted) \(copy)"
            copy += 1
        }
        return name
    }

    /// The connector on this Mac that stands for one a teammate file expects.
    private func localConnector(for need: TeammateFile.ConnectorNeed) -> Connector? {
        rest.connectors.first { need.templateID != nil ? $0.templateID == need.templateID : $0.name == need.name }
    }

    /// Adds one teammate from a file. Its skills are installed unless one of the same name is
    /// already here; its routines arrive paused; it gets the connectors this Mac already has.
    func add(_ file: TeammateFile, as name: String) throws -> ImportedTeammate {
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("muster-import-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: staging) }
        var skillIDs: [String] = []
        for copy in file.skills {
            let folder = try file.unpack(copy, into: staging)
            do {
                skillIDs.append(try installSkill(from: folder).id)
            } catch SkillError.alreadyInstalled(let id) {
                skillIDs.append(id)
            }
        }

        // The same brain when this Mac has it with a key; otherwise the first one that can think.
        let usable = rest.providers.filter { !needsKey(on: $0) }
        let same = file.brain.flatMap { brain in rest.providers.first { $0.name == brain.provider } }
        let provider = same.flatMap { candidate in usable.contains { $0.id == candidate.id } ? candidate : nil }
            ?? usable.first ?? same ?? rest.providers[0]
        let model = provider.id == same?.id ? file.brain?.model ?? provider.defaultModel : provider.defaultModel

        var granted: [AgentConnector] = []
        var missing: [String] = []
        for need in file.connectors {
            if let local = localConnector(for: need) {
                granted.append(AgentConnector(connectorID: local.id))
            } else {
                missing.append(need.name)
            }
        }

        var agent = Agent(
            name: name, role: file.role, instructions: file.instructions,
            providerID: provider.id, model: model, tint: file.tint, look: file.look,
            connectors: granted, skills: skillIDs,
            customLook: file.customLook.flatMap { try? CustomLook.read(CustomLookExport.json($0)) }
        )
        if LocalBrain(providerID: provider.id)?.requiresFullAccess == true {
            agent.fullAccess = true
            agent.trustsWeb = true
        }
        state.agents.append(agent)
        state.routines += file.routines.map {
            Routine(
                agentID: agent.id, title: $0.title, instructions: $0.instructions, schedule: $0.schedule,
                enabled: false, nextRun: $0.schedule.next(after: clock()), aloud: $0.aloud,
                dryRun: Routine.looksLikeItActs($0.instructions)
            )
        }
        return ImportedTeammate(agent: agent, missingConnectors: missing)
    }
}
