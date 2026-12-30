import Foundation

/// A ready-made team of teammates plus a shared Room so a startup or studio can spin up
/// multi-model collaboration in one click.
public struct CrewTemplate: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var roomName: String
    public var summary: String
    public var category: String
    /// IDs from `TeammateCatalog` for crews built from standard templates. Empty for custom-spec
    /// packs like the built-in 3-model Code Review Crew.
    public var teammateIDs: [String]

    public init(
        id: String, name: String, roomName: String, summary: String, category: String,
        teammateIDs: [String]
    ) {
        self.id = id
        self.name = name
        self.roomName = roomName
        self.summary = summary
        self.category = category
        self.teammateIDs = teammateIDs
    }

    public var resolvedTeammates: [TeammateTemplate] {
        teammateIDs.compactMap(TeammateCatalog.template(id:))
    }

    public var memberCount: Int {
        id == "code-review" ? 3 : resolvedTeammates.count
    }
}

/// Curated multi-teammate squads for startups, engineering/CI-CD, design/marketing/video, and
/// multi-model code review.
public enum CrewCatalog {
    public static let templates: [CrewTemplate] = [
        CrewTemplate(
            id: "startup-core",
            name: "Startup Core",
            roomName: "Startup HQ",
            summary: "CTO, CMO, Code Builder, CI/CD & DevOps, and Canva Designer in one HQ Room to take ideas from spec to launch.",
            category: "Startup",
            teammateIDs: ["cto-architect", "cmo-growth", "code-builder", "devops-cicd", "canva-designer"]
        ),
        CrewTemplate(
            id: "engineering-cicd",
            name: "Engineering & CI/CD",
            roomName: "Engineering & CI/CD",
            summary: "CTO, Code Builder, CI/CD & DevOps, and Code Reviewer wired for GitHub, Context7, Vercel, Cloudflare and Sentry.",
            category: "Engineering",
            teammateIDs: ["cto-architect", "code-builder", "devops-cicd", "code-reviewer"]
        ),
        CrewTemplate(
            id: "creative-video-studio",
            name: "Marketing, Design & Video Studio",
            roomName: "Creative Studio",
            summary: "CMO, Video Director, Canva Designer, and Ad & Reel Studio wired for Higgsfield, Picsart, fal.ai and Canva.",
            category: "Creative",
            teammateIDs: ["cmo-growth", "video-director", "canva-designer", "ad-reel-studio"]
        ),
        CrewTemplate(
            id: "code-review",
            name: "Code Review Crew",
            roomName: "Code Review",
            summary: "Architect, Reviewer, and Security in one Room. Pick any project folder for parallel multi-model PR reviews.",
            category: "Engineering",
            teammateIDs: []
        ),
    ]

    public static func template(id: String) -> CrewTemplate? {
        templates.first { $0.id == id }
    }
}
