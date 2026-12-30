import Foundation

/// Skills: the library, a teammate's own, and the tools that read them (ADR 0011).
extension AppModel {
    // MARK: Skills

    /// Where the crew's skills live: next to the state file, like the workspaces.
    public var skillLibrary: SkillLibrary {
        SkillLibrary(root: store.fileURL.deletingLastPathComponent().appendingPathComponent("Skills"))
    }

    /// Installed skills, read again whenever one is added or removed.
    public var skills: [Skill] {
        // Read from disk once per change, not on every redraw: the message field asks on each key.
        if let cached = skillCache, cached.version == skillsVersion { return cached.skills }
        let skills = skillLibrary.list()
        skillCache = (skillsVersion, skills)
        return skills
    }

    /// The installed skills this teammate may use.
    public func skills(of agent: Agent) -> [Skill] {
        let wanted = Set(agent.skills)
        return skills.filter { wanted.contains($0.id) }
    }

    @discardableResult
    public func installSkill(from folder: URL) throws -> Skill {
        let skill = try skillLibrary.install(from: folder)
        skillsVersion += 1
        return skill
    }

    @discardableResult
    public func installSkill(_ template: SkillTemplate) throws -> Skill {
        let skill = try skillLibrary.install(template)
        skillsVersion += 1
        return skill
    }

    /// Installs any missing built-in starter skills from `SkillCatalog` and returns their IDs.
    func ensureStarterSkills(_ ids: [String]) -> [String] {
        var resolved: [String] = []
        var installedAny = false
        for id in ids {
            if let existing = skillLibrary.skill(id) {
                resolved.append(existing.id)
                continue
            }
            guard let template = SkillCatalog.template(id: id) else { continue }
            if let installed = try? skillLibrary.ensureInstalled(template) {
                resolved.append(installed.id)
                installedAny = true
            }
        }
        if installedAny { skillsVersion += 1 }
        return resolved
    }

    public func removeSkill(_ id: String) throws {
        try skillLibrary.remove(id)
        for index in rest.agents.indices {
            state.agents[index].skills.removeAll { $0 == id }
        }
        skillsVersion += 1
        save()
    }

    /// Gives or takes a skill from exactly these teammates.
    public func setTeammates(_ agentIDs: Set<UUID>, usingSkill id: String) {
        for index in rest.agents.indices {
            let has = rest.agents[index].skills.contains(id)
            let wants = agentIDs.contains(rest.agents[index].id)
            if wants && !has { state.agents[index].skills.append(id) }
            if !wants && has { state.agents[index].skills.removeAll { $0 == id } }
        }
        save()
    }

    public func teammates(usingSkill id: String) -> [Agent] {
        rest.agents.filter { $0.skills.contains(id) }
    }

    func useSkill(_ call: ToolCall, as agent: Agent) -> String {
        struct Arguments: Decodable { let skill: String; let path: String? }
        guard let arguments = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)) else {
            return "The arguments were not valid JSON with `skill`."
        }
        let mine = skills(of: agent)
        guard let skill = mine.first(where: {
            $0.id == arguments.skill || $0.name.caseInsensitiveCompare(arguments.skill) == .orderedSame
        }) else {
            return "You have no skill called \(arguments.skill). Yours: \(mine.map(\.id).joined(separator: ", "))."
        }
        if call.name == "read_skill_file" {
            guard let path = arguments.path, let text = skillLibrary.read(path, in: skill.id) else {
                return "No file \(arguments.path ?? "") in \(skill.id)."
            }
            return text
        }
        guard let text = skillLibrary.instructions(for: skill.id) else { return "\(skill.id) could not be read." }
        addCard(Activity(
            kind: .skill, subject: skill.name, status: .done
        ), to: agent.id)
        return text
    }

    static let skillTools: [ToolSpec] = [
        ToolSpec(
            name: "use_skill",
            description: "Load one of your skills: its instructions, and the files it carries.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object(["skill": .object(["type": .string("string"), "description": .string("The skill's name as listed.")])]),
                "required": .array([.string("skill")]),
            ])
        ),
        ToolSpec(
            name: "read_skill_file",
            description: "Read a file a skill carries, by the path use_skill listed.",
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "skill": .object(["type": .string("string")]),
                    "path": .object(["type": .string("string")]),
                ]),
                "required": .array([.string("skill"), .string("path")]),
            ])
        ),
    ]
}
