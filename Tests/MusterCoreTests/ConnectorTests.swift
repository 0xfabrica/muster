import Foundation
import MusterCore
import Testing

// MARK: - JSON helpers

/// `JSONValue`'s convenience accessors are internal to `MusterCore`, so tests switch on its
/// public cases instead.
private enum JSON {
    static func object(_ value: JSONValue) -> [String: JSONValue]? {
        if case let .object(object) = value { return object }
        return nil
    }

    static func string(_ value: JSONValue?) -> String? {
        guard case let .string(string)? = value else { return nil }
        return string
    }
}

// MARK: - Names and approvals

@Suite("Connector tools")
struct ConnectorToolsTests {
    @Test func slugsAreLowercaseAndProviderFriendly() {
        #expect(ConnectorTools.slug("GitHub MCP") == "github_mcp")
        #expect(ConnectorTools.slug("  Slack ") == "slack")
        #expect(ConnectorTools.slug("Files & folders") == "files_folders")
        #expect(ConnectorTools.slug("Playwright") == "playwright")
        #expect(ConnectorTools.slug("") == "connector")
        #expect(ConnectorTools.slug("---") == "connector")
    }

    @Test func exposedNamesAreSanitizedAndCappedAt64Characters() {
        #expect(ConnectorTools.exposedName(connectorSlug: "github", tool: "search_issues")
            == "github__search_issues")
        #expect(ConnectorTools.exposedName(connectorSlug: "github", tool: "search issues (v2)")
            == "github__search_issues__v2")
        #expect(ConnectorTools.exposedName(connectorSlug: "github", tool: "!!!") == "github__tool")

        let capped = ConnectorTools.exposedName(
            connectorSlug: String(repeating: "a", count: 80),
            tool: String(repeating: "b", count: 80)
        )
        #expect(capped.count == ConnectorTools.maxNameLength)
        #expect(capped == String(repeating: "a", count: 61) + "__b")
    }

    @Test func twoConnectorsWithTheSameNameGetDistinctToolNames() throws {
        let first = Connector(name: "GitHub", transport: .http(url: URL(string: "https://mcp.test/a")!))
        let second = Connector(name: "GitHub", transport: .http(url: URL(string: "https://mcp.test/b")!))
        let tool = MCPTool(name: "search_issues", isReadOnly: true)

        let built = ConnectorTools.build(assigned: [(first, [tool]), (second, [tool])])
        #expect(built.specs.map(\.name) == ["github__search_issues", "github_2__search_issues"])
        #expect(built.mapping.count == 2)
        let firstRef = try #require(built.mapping["github__search_issues"])
        #expect(firstRef.connectorID == first.id)
        #expect(firstRef.toolName == "search_issues")
        #expect(firstRef.isReadOnly)
        #expect(built.mapping["github_2__search_issues"]?.connectorID == second.id)

        // Two tools of one connector whose sanitized names collide also stay distinct.
        let colliding = ConnectorTools.build(assigned: [(
            first, [MCPTool(name: "search issues"), MCPTool(name: "search_issues")]
        )])
        #expect(Set(colliding.specs.map(\.name)).count == 2)
    }

    @Test func veryLongNamesWithCollidingToolsStillGetUniqueShortNames() {
        // Regression: this used to loop forever, because the disambiguating suffix was cut off
        // by the 64-character limit and the name never changed.
        let longName = String(repeating: "a", count: 70)
        let first = Connector(name: longName, transport: .http(url: URL(string: "https://mcp.test/a")!))
        let second = Connector(name: longName, transport: .http(url: URL(string: "https://mcp.test/b")!))
        let tools = [MCPTool(name: "search_issues"), MCPTool(name: "search_users")]

        let built = ConnectorTools.build(assigned: [(first, tools), (second, [tools[0]])])
        #expect(built.specs.count == 3)
        #expect(Set(built.specs.map(\.name)).count == 3)  // 2 tools + 1 from the duplicate
        for spec in built.specs {
            #expect(!spec.name.isEmpty)
            #expect(spec.name.count <= ConnectorTools.maxNameLength)
            #expect(spec.name.unicodeScalars.allSatisfy { $0.isASCII })
        }
        #expect(Set(built.mapping.keys) == Set(built.specs.map(\.name)))
        #expect(Set(built.mapping.values.map(\.toolName)) == Set(["search_issues", "search_users"]))

        // The suffix is inside the limit, so a retry always produces a different name.
        let longSlug = String(repeating: "b", count: 70)
        let plain = ConnectorTools.exposedName(connectorSlug: longSlug, tool: "search")
        let retried = ConnectorTools.exposedName(connectorSlug: longSlug, tool: "search", attempt: 12)
        #expect(retried != plain)
        #expect(retried.hasSuffix("_12"))
        #expect(retried.count <= ConnectorTools.maxNameLength)
        #expect(plain.count <= ConnectorTools.maxNameLength)
    }

    @Test func unicodeConnectorAndToolNamesExposeAsAscii() throws {
        // Regression: providers only accept [A-Za-z0-9_-] in a tool name.
        #expect(ConnectorTools.slug("Café") == "cafe")
        #expect(ConnectorTools.slug("Café ☕️") == "cafe")
        #expect(ConnectorTools.slug("日本語") == "connector")
        #expect(ConnectorTools.slug("Ünïcode Tools") == "unicode_tools")

        for name in ["Café", "日本語", "Ünïcode Tools", "Café ☕️"] {
            let slug = ConnectorTools.slug(name)
            #expect(slug.unicodeScalars.allSatisfy { $0.isASCII })
            #expect(slug.allSatisfy { $0.isLowercase || $0.isNumber || $0 == "_" })

            let connector = Connector(
                name: name, transport: .http(url: URL(string: "https://mcp.test/x")!)
            )
            let built = ConnectorTools.build(assigned: [(
                connector, [MCPTool(name: "Search ✨ issues", title: "Search")]
            )])
            #expect(built.specs.count == 1)
            let spec = try #require(built.specs.first)
            #expect(!spec.name.isEmpty)
            #expect(spec.name.count <= ConnectorTools.maxNameLength)
            #expect(spec.name.unicodeScalars.allSatisfy { $0.isASCII })
            #expect(Set(built.mapping.keys) == Set(built.specs.map(\.name)))
        }
    }

    @Test func buildFillsSchemasAndDescribesTools() throws {
        let connector = Connector(name: "Notion", transport: .stdio(command: "npx", arguments: []))
        var bare = MCPTool(name: "read_page")
        bare.inputSchema = .object([:])
        let titled = MCPTool(
            name: "search", title: "Search pages",
            inputSchema: .object(["type": .string("object")])
        )
        let notes = ["Notion is on your list but could not start."]

        let built = ConnectorTools.build(assigned: [(connector, [bare, titled])], notes: notes)

        let read = try #require(built.specs.first { $0.name == "notion__read_page" })
        #expect(JSON.string(JSON.object(read.parameters)?["type"]) == "object")
        let properties = JSON.object(JSON.object(read.parameters)?["properties"] ?? .null)
        #expect(properties?.isEmpty == true)
        #expect(read.description == "Notion: read_page")  // no summary: falls back to the name

        let search = try #require(built.specs.first { $0.name == "notion__search" })
        #expect(search.description == "Notion: Search pages")
        #expect(JSON.string(JSON.object(search.parameters)?["type"]) == "object")

        #expect(built.notes.first == "Connected apps you can use with your tools: Notion.")
        #expect(built.notes.contains("Notion is on your list but could not start."))
        #expect(!built.isEmpty)
    }

    @Test func anEmptyToolsetIsEmpty() {
        let empty = ConnectorToolset.empty
        #expect(empty.isEmpty)
        #expect(empty.specs.isEmpty)
        #expect(empty.mapping.isEmpty)
        #expect(empty.notes.isEmpty)

        let built = ConnectorTools.build(assigned: [], notes: [])
        #expect(built.isEmpty)
    }

    @Test func approvalsFollowTheAnnotationsAndTheTrust() {
        // Only read-only tools on a trusted connector may run on their own.
        #expect(ConnectorTools.needsApproval(isReadOnly: true, allowsReadOnly: true) == false)
        #expect(ConnectorTools.needsApproval(isReadOnly: true, allowsReadOnly: false) == true)
        #expect(ConnectorTools.needsApproval(isReadOnly: false, allowsReadOnly: true) == true)
        #expect(ConnectorTools.needsApproval(isReadOnly: false, allowsReadOnly: false) == true)

        // Full access drops the card for reads and changes, never for a destructive tool.
        #expect(!ConnectorTools.needsApproval(isReadOnly: false, isDestructive: false, allowsReadOnly: false, fullAccess: true))
        #expect(ConnectorTools.needsApproval(isReadOnly: false, isDestructive: true, allowsReadOnly: true, fullAccess: true))

        // A destructive hint outranks read-only trust, and `readOnlyHint` alone cannot save it.
        #expect(ConnectorTools.needsApproval(isReadOnly: true, isDestructive: false, allowsReadOnly: true)
            == false)
        #expect(ConnectorTools.needsApproval(isReadOnly: true, isDestructive: true, allowsReadOnly: true)
            == true)
        #expect(ConnectorTools.needsApproval(isReadOnly: true, isDestructive: true, allowsReadOnly: false)
            == true)
        #expect(ConnectorTools.needsApproval(isReadOnly: false, isDestructive: true, allowsReadOnly: true)
            == true)
        #expect(ConnectorTools.needsApproval(isReadOnly: false, isDestructive: false, allowsReadOnly: true)
            == true)
    }

    @Test func buildKeepsTheDestructiveHint() throws {
        let connector = Connector(name: "GitHub", transport: .http(url: URL(string: "https://mcp.test/g")!))
        let readOnly = MCPTool(name: "search_issues", isReadOnly: true)
        let destructive = MCPTool(name: "delete_issue", isReadOnly: true, isDestructive: true)
        let built = ConnectorTools.build(assigned: [(connector, [readOnly, destructive])])

        let search = try #require(built.mapping["github__search_issues"])
        #expect(search.isReadOnly)
        #expect(!search.isDestructive)
        let delete = try #require(built.mapping["github__delete_issue"])
        #expect(delete.isReadOnly)
        #expect(delete.isDestructive)
    }

    @Test func headerAndEnvironmentNamesAreValidated() {
        #expect(ConnectorTools.isValidHeaderName("Authorization"))
        #expect(ConnectorTools.isValidHeaderName("X-Api-Key"))
        #expect(ConnectorTools.isValidHeaderName("X_Custom.1"))
        #expect(!ConnectorTools.isValidHeaderName("Bad Header"))
        #expect(!ConnectorTools.isValidHeaderName("a:b"))
        #expect(!ConnectorTools.isValidHeaderName(""))
        #expect(!ConnectorTools.isValidHeaderName("a\r\nb"))
        #expect(!ConnectorTools.isValidHeaderName(String(repeating: "a", count: 101)))

        #expect(ConnectorTools.isValidEnvironmentName("NOTION_TOKEN"))
        #expect(ConnectorTools.isValidEnvironmentName("_X"))
        #expect(ConnectorTools.isValidEnvironmentName("A1"))
        #expect(!ConnectorTools.isValidEnvironmentName("1X"))
        #expect(!ConnectorTools.isValidEnvironmentName("BAD-NAME"))
        #expect(!ConnectorTools.isValidEnvironmentName("A B"))
        #expect(!ConnectorTools.isValidEnvironmentName(""))
    }
}

// MARK: - Catalog

@Suite("Connector catalog")
struct ConnectorCatalogTests {
    @Test func everyTemplateIsWellFormedAndMakesAValidConnector() throws {
        let templates = ConnectorCatalog.templates
        #expect(templates.count >= 6)
        #expect(Set(templates.map(\.id)).count == templates.count)

        for template in templates {
            #expect(!template.name.trimmingCharacters(in: .whitespaces).isEmpty)
            #expect(!template.summary.trimmingCharacters(in: .whitespaces).isEmpty)
            #expect(!template.symbol.trimmingCharacters(in: .whitespaces).isEmpty)
            #expect(!template.category.title.isEmpty)
            #expect(template.id == template.id.lowercased())
            switch template.transport {
            case let .http(url):
                #expect(["http", "https"].contains(url.scheme?.lowercased() ?? ""))
                #expect(url.host() != nil)
            case let .stdio(command, arguments):
                #expect(!command.trimmingCharacters(in: .whitespaces).isEmpty)
                #expect(!arguments.isEmpty)
            }

            let made = template.makeConnector()
            #expect(made.templateID == template.id)
            #expect(made.name == template.name)
            #expect(made.symbol == template.symbol)
            #expect(made.fields == template.fields)
            #expect(made.enabled)
            #expect(made.transport.symbol == template.transport.symbol)
        }
    }

    @Test func makeConnectorExpandsTheHomeFolder() throws {
        let filesystem = try #require(ConnectorCatalog.templates.first { $0.id == "filesystem" })
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard case let .stdio(command, arguments) = filesystem.makeConnector().transport else {
            Issue.record("the Files template should run a command")
            return
        }
        #expect(!command.contains("~"))
        #expect(arguments.contains("\(home)/Documents"))
        #expect(arguments.contains(where: { $0.contains("~") }) == false)
    }

    @Test func searchMatchesNamesSummariesAndCategories() {
        #expect(ConnectorCatalog.search("") == ConnectorCatalog.templates)
        #expect(ConnectorCatalog.search("   ") == ConnectorCatalog.templates)
        #expect(ConnectorCatalog.search("git").map(\.id) == ["github"])
        #expect(ConnectorCatalog.search("NOTION").map(\.id) == ["notion"])
        #expect(ConnectorCatalog.search("browser").map(\.id) == ["playwright"])
        #expect(ConnectorCatalog.search("docs").map(\.id) == ["supabase", "cloudflare", "shopify", "context7"])
        #expect(ConnectorCatalog.search("payments").map(\.id) == ["stripe", "paypal", "square", "hubspot", "twenty"])
        #expect(ConnectorCatalog.search("zzzz-nothing").isEmpty)

        let developers = ConnectorCatalog.templates(in: .developer)
        #expect(!developers.isEmpty)
        #expect(developers.allSatisfy { $0.category == .developer })
        #expect(developers.map(\.id) == ["supabase", "sentry", "vercel", "cloudflare", "github", "playwright", "shopify", "context7"])
        #expect(ConnectorCatalog.templates(in: .communication).map(\.id) == ["intercom", "slack", "resend"])
        #expect(ConnectorCatalog.templates(in: .design).map(\.id) == ["figma", "canva", "higgsfield", "picsart", "fal", "webflow"])
        #expect(ConnectorCatalog.search("video").map(\.id) == ["higgsfield", "picsart", "fal"])
        let picsart = ConnectorCatalog.template(id: "picsart")
        #expect(picsart?.signIn == true)
        #expect(picsart?.transport == .http(url: URL(string: "https://api.picsart.com/gen-ai/mcp")!))
        let fal = ConnectorCatalog.template(id: "fal")
        #expect(fal?.signIn == true)
        #expect(fal?.transport == .http(url: URL(string: "https://mcp.fal.ai/mcp")!))
        // n8n is the person's own instance: its address is theirs to set, its token a bearer header.
        #expect(ConnectorCatalog.search("datasets").map(\.id) == ["huggingface"])
        #expect(ConnectorCatalog.search("email").map(\.id).contains("resend"))
        let n8n = ConnectorCatalog.templates(in: .automation).first { $0.id == "n8n" }
        #expect(ConnectorCatalog.search("workflows").map(\.id).contains("n8n"))
        #expect(n8n?.fields.map(\.id) == ["Authorization"] && n8n?.fields.first?.bearer == true)
        let firecrawl = ConnectorCatalog.template(id: "firecrawl")
        #expect(firecrawl?.signIn == true)
        #expect(firecrawl?.transport == .http(url: URL(string: "https://mcp.firecrawl.dev/v2/mcp-oauth")!))
        let firecrawlAPI = ConnectorCatalog.template(id: "firecrawl-api")
        #expect(firecrawlAPI?.signIn == false)
        #expect(firecrawlAPI?.transport == .http(url: URL(string: "https://mcp.firecrawl.dev/v2/mcp")!))
        #expect(firecrawlAPI?.fields.map(\.id) == ["Authorization"] && firecrawlAPI?.fields.first?.bearer == true)
        let strava = ConnectorCatalog.template(id: "strava")
        #expect(strava?.category == .health)
        #expect(strava?.brand == "strava")
        #expect(strava?.signIn == false)
        #expect(strava?.fields.map(\.id) == [
            "STRAVA_CLIENT_ID",
            "STRAVA_CLIENT_SECRET",
            "STRAVA_ACCESS_TOKEN",
            "STRAVA_REFRESH_TOKEN",
        ])
        #expect(ConnectorCatalog.search("strava").map(\.id) == ["strava"])
        #expect(ConnectorCatalog.search("fitness").map(\.id) == ["strava"])
        #expect(ConnectorCatalog.templates(in: .health).map(\.id) == ["strava"])
        // Sign-in entries are hosted https servers that ask for no values.
        for template in ConnectorCatalog.templates where template.signIn {
            guard case let .http(url) = template.transport else { Issue.record("\(template.id) is not https"); continue }
            #expect(url.scheme == "https")
            #expect(template.fields.isEmpty)
        }
        #expect(ConnectorCategory.allCases.allSatisfy { !$0.title.isEmpty })
    }

    @Test func everyPackageRunThroughNpxIsPinned() {
        for template in ConnectorCatalog.templates {
            guard case let .stdio(command, arguments) = template.transport, command == "npx" else { continue }
            let package = arguments.first { $0 != "-y" && !$0.hasPrefix("--") } ?? ""
            let version = package.dropFirst().split(separator: "@").last.map(String.init) ?? ""
            #expect(version.first?.isNumber == true, "\(template.id): \(package)")
        }
    }

    @Test func playwrightUsesRealChromeSandboxedWithAFreshProfile() throws {
        let template = try #require(ConnectorCatalog.template(id: "playwright"))
        guard case let .stdio(_, arguments) = template.transport else { Issue.record("not stdio"); return }
        #expect(arguments.contains("--sandbox"))
        #expect(arguments.contains("--isolated"))
        #expect(!arguments.contains("--no-sandbox"))
        let browser = try #require(arguments.firstIndex(of: "--browser"))
        #expect(arguments[browser + 1] == "chrome")
    }

    @Test func connectorsAddedUnpinnedArePinnedAtLaunch() throws {
        func saved(_ id: String, _ arguments: [String]) -> Connector {
            Connector(name: id, transport: .stdio(command: "npx", arguments: arguments), templateID: id)
        }
        let state = AppState(
            providers: ProviderConfig.presets(),
            agents: [],
            connectors: [
                saved("playwright", ["-y", "@playwright/mcp@latest"]),
                saved("filesystem", ["-y", "@modelcontextprotocol/server-filesystem", "/Users/marta/Projects"]),
                saved("context7", ["-y", "@upstash/context7-mcp@4.4.2"]),
            ]
        ).migrated()

        let arguments = state.connectors.map { connector -> [String] in
            if case let .stdio(_, arguments) = connector.transport { return arguments }
            return []
        }
        #expect(arguments[0] == ["-y", "@playwright/mcp@0.0.83", "--browser", "chrome", "--sandbox", "--isolated"])
        // The person's folder stays; only the package gets its version.
        #expect(arguments[1] == ["-y", "@modelcontextprotocol/server-filesystem@1.0.0", "/Users/marta/Projects"])
        #expect(arguments[2] == ["-y", "@upstash/context7-mcp@4.4.2"])
    }

    @Test func catalogEntriesAreUniqueAndUpcomingOnesCannotBeAdded() {
        let ids = ConnectorCatalog.templates.map(\.id) + ConnectorCatalog.upcoming.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(ConnectorCatalog.template(id: "gmail") == nil)
        #expect(ConnectorCatalog.searchUpcoming("jira").map(\.id) == ["jira"])
        #expect(ConnectorCatalog.template(id: "stripe")?.brand == "stripe")
        // Every value a template asks for is a valid environment or header name.
        for template in ConnectorCatalog.templates {
            for field in template.fields {
                let valid = field.kind == .environment
                    ? ConnectorTools.isValidEnvironmentName(field.id)
                    : ConnectorTools.isValidHeaderName(field.id)
                #expect(valid, "\(template.id): \(field.id)")
            }
        }
    }

    @Test func transportSummariesAndSymbolsReadWell() {
        let command = ConnectorTransport.stdio(command: "npx", arguments: ["-y", "pkg"])
        #expect(command.summary == "npx -y pkg")
        #expect(command.symbol == "terminal")
        let address = ConnectorTransport.http(url: URL(string: "https://mcp.test/mcp")!)
        #expect(address.summary == "https://mcp.test/mcp")
        #expect(address.symbol == "network")
    }

    @Test func aConnectorSavedByAnOlderVersionStillDecodes() throws {
        let id = UUID()
        let legacy = #"{"id":"\#(id.uuidString)","name":"Local","transport":{"kind":"stdio","command":"npx","arguments":[]}}"#
        let connector = try JSONDecoder().decode(Connector.self, from: Data(legacy.utf8))
        #expect(connector.id == id)
        #expect(connector.name == "Local")
        #expect(connector.symbol == "puzzlepiece.extension")
        #expect(connector.fields.isEmpty)
        #expect(connector.enabled)
        #expect(connector.templateID == nil)
    }
}

// MARK: - State

@Suite("Connector state")
struct ConnectorStateTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    @Test func oldStateWithoutConnectorsStillDecodes() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.initial())

        // Take the file back to a version written before connectors existed.
        let data = try Data(contentsOf: store.fileURL)
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "connectors")
        var agents = try #require(json["agents"] as? [[String: Any]])
        for index in agents.indices { agents[index].removeValue(forKey: "connectors") }
        json["agents"] = agents
        try JSONSerialization.data(withJSONObject: json).write(to: store.fileURL)

        let loaded = try #require(try store.load())
        #expect(loaded.connectors.isEmpty)
        #expect(loaded.agents.allSatisfy { $0.connectors.isEmpty })
    }

    @Test func aConnectorAndItsAssignmentsRoundTrip() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let token = ConnectorField(
            id: "Authorization", kind: .header, label: "Personal access token",
            hint: "A fine-grained token.", bearer: true
        )
        let notionToken = ConnectorField(id: "NOTION_TOKEN", kind: .environment, label: "Integration token")
        let github = Connector(
            name: "GitHub", symbol: "chevron.left.forwardslash.chevron.right",
            transport: .http(url: URL(string: "https://api.githubcopilot.com/mcp/")!),
            fields: [token], templateID: "github"
        )
        let notion = Connector(
            name: "Notion", symbol: "doc.text",
            transport: .stdio(command: "npx", arguments: ["-y", "@notionhq/notion-mcp-server"]),
            fields: [notionToken], templateID: "notion"
        )
        var state = AppState.initial()
        state.connectors = [github, notion]
        state.agents[0].connectors = [
            AgentConnector(connectorID: github.id, allowsReadOnly: true),
            AgentConnector(connectorID: notion.id),
        ]
        try store.save(state)

        let loaded = try #require(try store.load())
        #expect(loaded.connectors == [github, notion])
        #expect(loaded.agents[0].connectors == state.agents[0].connectors)

        // Only names live in the file, never values.
        let raw = try String(contentsOf: store.fileURL, encoding: .utf8)
        #expect(raw.contains("Authorization"))
        #expect(!raw.contains("ghp_secret"))
        #expect(!raw.contains("notion-secret"))
    }

    @MainActor @Test func aConnectorIsGivenToExactlyTheChosenTeammates() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try store.save(AppState.demo())
        let model = AppModel.offline(store: store, secrets: MemorySecrets())
        let stripe = model.addConnector(try #require(ConnectorCatalog.template(id: "stripe")).makeConnector())
        let lead = try #require(model.agents.first { $0.name == "Lead" })
        let fleet = try #require(model.agents.first { $0.name == "Fleet" })
        #expect(model.teammates(using: stripe.id).isEmpty)

        model.setTeammates([lead.id, fleet.id], using: stripe.id)
        #expect(model.teammates(using: stripe.id).map(\.name) == ["Lead", "Fleet"])

        // Trust survives for a teammate that keeps the connector.
        var trusted = try #require(model.agent(fleet.id))
        let index = try #require(trusted.connectors.firstIndex { $0.connectorID == stripe.id })
        trusted.connectors[index].allowsReadOnly = true
        model.updateAgent(trusted)
        model.setTeammates([fleet.id], using: stripe.id)
        #expect(model.teammates(using: stripe.id).map(\.name) == ["Fleet"])
        #expect(model.agent(fleet.id)?.connectors.first { $0.connectorID == stripe.id }?.allowsReadOnly == true)
        model.flushSave()
        #expect(try store.load()?.agents.first { $0.id == lead.id }?.connectors.contains { $0.connectorID == stripe.id } == false)
    }

    @Test func theRetiredDeepSeekModelMigrates() throws {
        var state = AppState.initial()
        let deepSeek = ProviderConfig(
            name: "DeepSeek",
            baseURL: URL(string: "https://api.deepseek.com/v1")!,
            defaultModel: "deepseek-chat"
        )
        state.providers = state.providers.filter { $0.name != "DeepSeek" } + [deepSeek]
        var lead = state.agents[0]
        lead.providerID = deepSeek.id
        lead.model = "deepseek-chat"
        let markets = Agent(name: "Markets", providerID: deepSeek.id, model: "deepseek-reasoner")
        state.agents = [lead, markets]

        let migrated = state.migrated()
        #expect(migrated.providers.first { $0.name == "DeepSeek" }?.defaultModel == "deepseek-flash")
        #expect(migrated.agents.first { $0.id == lead.id }?.model == "deepseek-flash")
        // A model picked on purpose is not touched.
        #expect(migrated.agents.first { $0.id == markets.id }?.model == "deepseek-reasoner")
    }
}

// MARK: - The harness

/// A scripted MCP client: keeps what the harness asked, answers what the test says, and
/// records how it was stopped. A fake client is injected through `makeConnectorClient`.
final class FakeMCPClient: MCPClientProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [(name: String, arguments: JSONValue)] = []
    private var connectCount = 0
    private var listCount = 0
    private var closeCount = 0
    private var terminateCount = 0
    private let tools: [MCPTool]
    private let result: MCPToolResult
    private let connectFailure: (any Error)?
    private let callFailure: (any Error)?
    /// Lets a test hold `connect()` open while it changes the world underneath, e.g. to race a
    /// start against a delete.
    private let onConnect: (@Sendable () async -> Void)?

    init(
        tools: [MCPTool],
        result: MCPToolResult = MCPToolResult(text: "ok"),
        connectFailure: (any Error)? = nil,
        callFailure: (any Error)? = nil,
        onConnect: (@Sendable () async -> Void)? = nil
    ) {
        self.tools = tools
        self.result = result
        self.connectFailure = connectFailure
        self.callFailure = callFailure
        self.onConnect = onConnect
    }

    var callRecords: [(name: String, arguments: JSONValue)] { lock.withLock { calls } }
    var connects: Int { lock.withLock { connectCount } }
    var lists: Int { lock.withLock { listCount } }
    var closes: Int { lock.withLock { closeCount } }
    var terminates: Int { lock.withLock { terminateCount } }

    func connect(timeout: Duration) async throws {
        lock.withLock { connectCount += 1 }
        if let onConnect { await onConnect() }
        if let connectFailure { throw connectFailure }
    }

    func listTools(timeout: Duration) async throws -> [MCPTool] {
        lock.withLock { listCount += 1 }
        return tools
    }

    func callTool(_ name: String, arguments: JSONValue, timeout: Duration) async throws -> MCPToolResult {
        lock.withLock { calls.append((name, arguments)) }
        if let callFailure { throw callFailure }
        return result
    }

    func close() async {
        lock.withLock { closeCount += 1 }
    }

    func terminate() {
        lock.withLock { terminateCount += 1 }
    }
}

/// A one-shot gate a fake client's `connect()` can wait on, so a test can act while a start is
/// in flight and then let it finish. `isWaiting` tells the test the connect has been reached.
final class AsyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var opened = false
    private var entered = false

    var isWaiting: Bool { lock.withLock { entered } }

    func wait() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeNow = lock.withLock { () -> Bool in
                entered = true
                if opened { return true }
                self.continuation = continuation
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func open() {
        let waiter = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            opened = true
            let waiter = continuation
            continuation = nil
            return waiter
        }
        waiter?.resume()
    }
}

@MainActor
@Suite("Connector harness", .serialized)
struct ConnectorHarnessTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    struct Harness {
        let model: AppModel
        let agentID: UUID
        let connector: Connector
        let clients: Locked<[FakeMCPClient]>
    }

    /// A model with one teammate assigned to one connector, and a fake client per factory call.
    func makeHarness(
        provider: ScriptedProvider,
        tools: [MCPTool] = [MCPTool(name: "search_issues", summary: "Find issues", isReadOnly: true)],
        allowsReadOnly: Bool = false,
        fields: [ConnectorField] = [],
        values: [String: String] = [:],
        secrets: MemorySecrets = .keyed,
        result: MCPToolResult = MCPToolResult(text: "ok"),
        connectFailure: (any Error)? = nil,
        callFailure: (any Error)? = nil,
        callFailureOnce: Bool = false,
        onConnect: (@Sendable () async -> Void)? = nil,
        connectorName: String = "GitHub"
    ) throws -> Harness {
        let connector = Connector(
            name: connectorName,
            transport: .http(url: URL(string: "https://mcp.test/mcp")!),
            fields: fields
        )
        for (fieldID, value) in values {
            if let field = fields.first(where: { $0.id == fieldID }) {
                secrets.values[Connector.secretKey(connectorID: connector.id, field: field)] = value
            }
        }
        var state = AppState.initial()
        state.connectors = [connector]
        state.agents[0].connectors = [AgentConnector(connectorID: connector.id, allowsReadOnly: allowsReadOnly)]
        try store.save(state)

        let clients = Locked<[FakeMCPClient]>([])
        let model = AppModel.offline(
            store: store,
            secrets: secrets,
            makeProvider: { _, _ in provider },
            makeConnectorClient: { _, _ in
                // `callFailureOnce` lets the test prove the next turn starts a healthy client.
                let failsNow = callFailureOnce ? clients.value.isEmpty : (callFailure != nil)
                let client = FakeMCPClient(
                    tools: tools, result: result,
                    connectFailure: connectFailure, callFailure: failsNow ? callFailure : nil,
                    onConnect: onConnect
                )
                clients.value.append(client)
                return client
            }
        )
        return Harness(
            model: model, agentID: state.agents[0].id, connector: connector, clients: clients
        )
    }

    @Test func aLargeConnectorIsOfferedCompactlyAndStillReached() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        // Thirty tools with long descriptions: far past the budget for sending them all each time.
        let many = (1...30).map { n in
            MCPTool(name: "tool_\(n)", summary: String(repeating: "Does a careful thing. ", count: 12), isReadOnly: true)
        }
        let provider = ScriptedProvider([
            [call("connector_tool_details", #"{"tools":["github__tool_7"]}"#)],
            [call("use_connector_tool", #"{"tool":"github__tool_7","arguments":{"query":"is:open"}}"#, id: "call_2")],
            [.text("Done.")],
        ])
        let harness = try makeHarness(provider: provider, tools: many, allowsReadOnly: true)
        let model = harness.model
        model.send("check", to: harness.agentID)
        await model.waitForReply(harness.agentID)

        // The model was offered two tools, not thirty, and the list in its instructions.
        let offered = try #require(provider.received.first).tools.map(\.name)
        #expect(offered.contains("use_connector_tool") && offered.contains("connector_tool_details"))
        #expect(!offered.contains("github__tool_7"))
        let system = try #require(provider.received.first?.turns.first?.content)
        #expect(system.contains("github__tool_7"))
        // The details came back, then the call reached the connector with its arguments.
        let details = try #require(provider.received[1].turns.last?.content)
        #expect(details.contains("Does a careful thing"))
        let record = try #require(harness.clients.value.first?.callRecords.first)
        #expect(record.name == "tool_7")
        #expect(record.arguments == .object(["query": .string("is:open")]))
    }

    @Test func aToolCallShowsACardAndReachesTheConnector() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("github__search_issues", #"{"query":"is:open"}"#)],
            [.text("Two issues are open.")],
        ])
        let harness = try makeHarness(
            provider: provider, result: MCPToolResult(text: "Issue #12\nIssue #14")
        )
        let model = harness.model
        let agentID = harness.agentID

        model.send("check the issues", to: agentID)
        await eventually { model.isWaitingForApproval(agentID) }

        // The model saw the connector's tool under its exposed name.
        let specs = try #require(provider.received.first?.tools)
        #expect(specs.map(\.name).contains("github__search_issues"))
        let spec = try #require(specs.first { $0.name == "github__search_issues" })
        #expect(spec.description.hasPrefix("GitHub: Find issues"))

        // The call is on a card, waiting, and the server has not been asked yet.
        let waiting = try #require(model.messages(for: agentID).last { $0.activity != nil })
        #expect(waiting.activity?.kind == .connector)
        #expect(waiting.activity?.status == .waiting)
        #expect(waiting.activity?.app == "GitHub")
        #expect(waiting.activity?.subject == "search_issues")
        #expect(waiting.activity?.arguments?.contains("is:open") == true)
        let fake = try #require(harness.clients.value.first)
        #expect(fake.callRecords.isEmpty)
        #expect(model.status(of: harness.connector.id) == .ready(toolCount: 1))
        #expect(model.tools(of: harness.connector.id).map(\.name) == ["search_issues"])

        model.resolveApproval(waiting.id, approve: true)
        await model.waitForReply(agentID)

        // Right tool, right arguments, one call.
        #expect(fake.callRecords.count == 1)
        #expect(fake.callRecords.first?.name == "search_issues")
        let arguments = try #require(fake.callRecords.first?.arguments)
        #expect(arguments == .object(["query": .string("is:open")]))

        let done = try #require(model.messages(for: agentID).first { $0.id == waiting.id }?.activity)
        #expect(done.status == .done)
        #expect(done.output == "Issue #12\nIssue #14")
        let toolTurn = try #require(provider.received.last?.turns.last)
        #expect(toolTurn == ChatTurn(role: .tool, content: "Issue #12\nIssue #14", toolCallID: "call_1"))
        #expect(model.messages(for: agentID).last?.content == "Two issues are open.")
    }

    @Test func aTrustedReadOnlyToolRunsWithoutWaiting() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("github__search_issues", #"{"query":"villa"}"#)],
            [.text("Nothing open.")],
        ])
        let harness = try makeHarness(
            provider: provider, allowsReadOnly: true, result: MCPToolResult(text: "no open issues")
        )
        harness.model.send("anything open?", to: harness.agentID)
        await harness.model.waitForReply(harness.agentID)

        #expect(!harness.model.isWaitingForApproval(harness.agentID))
        let fake = try #require(harness.clients.value.first)
        #expect(fake.callRecords.count == 1)
        let card = try #require(harness.model.messages(for: harness.agentID).last { $0.activity != nil })
        #expect(card.activity?.status == .done)
        #expect(card.activity?.output == "no open issues")
        #expect(provider.received.last?.turns.last?.content == "no open issues")
        #expect(harness.model.messages(for: harness.agentID).last?.content == "Nothing open.")
    }

    @Test func aDeniedCallNeverReachesTheConnector() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("github__search_issues", #"{"query":"secret"}"#)],
            [.text("Okay, I won't.")],
        ])
        let harness = try makeHarness(provider: provider)
        harness.model.send("look it up", to: harness.agentID)
        await eventually { harness.model.isWaitingForApproval(harness.agentID) }
        let card = try #require(harness.model.messages(for: harness.agentID).last { $0.activity != nil })

        harness.model.resolveApproval(card.id, approve: false)
        await harness.model.waitForReply(harness.agentID)

        let fake = try #require(harness.clients.value.first)
        #expect(fake.callRecords.isEmpty)
        #expect(harness.model.messages(for: harness.agentID).first { $0.id == card.id }?.activity?.status == .denied)
        let answer = try #require(provider.received.last?.turns.last?.content)
        #expect(answer.contains("said no"))
        // A no does not drop the connector: it is still ready for another, permitted call.
        #expect(fake.terminates == 0)
        #expect(harness.model.status(of: harness.connector.id) == .ready(toolCount: 1))
        #expect(harness.model.messages(for: harness.agentID).last?.content == "Okay, I won't.")
    }

    @Test func writeToolsAlwaysAskEvenWhenReadOnlyToolsAreTrusted() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let create = MCPTool(name: "create_issue", summary: "Open an issue")  // no annotations
        let delete = MCPTool(
            name: "delete_issue", summary: "Delete an issue",
            isReadOnly: false, isDestructive: true
        )
        let provider = ScriptedProvider([
            [call("github__create_issue", #"{"title":"Leak"}"#)],
            [call("github__delete_issue", #"{"number":12}"#)],
            [.text("All done.")],
        ])
        let harness = try makeHarness(provider: provider, tools: [create, delete], allowsReadOnly: true)
        harness.model.send("tidy up", to: harness.agentID)

        await eventually { harness.model.isWaitingForApproval(harness.agentID) }
        let first = try #require(harness.model.messages(for: harness.agentID).last {
            $0.activity?.subject == "create_issue"
        })
        #expect(first.activity?.status == .waiting)
        let fake = try #require(harness.clients.value.first)
        #expect(fake.callRecords.isEmpty)
        harness.model.resolveApproval(first.id, approve: true)

        // A destructive tool still asks, even though the connector is trusted for reads.
        await eventually {
            harness.model.messages(for: harness.agentID).contains {
                $0.activity?.subject == "delete_issue" && $0.activity?.status == .waiting
            }
        }
        let second = try #require(harness.model.messages(for: harness.agentID).last {
            $0.activity?.subject == "delete_issue"
        })
        #expect(second.activity?.status == .waiting)
        #expect(fake.callRecords.map(\.name) == ["create_issue"])

        harness.model.resolveApproval(second.id, approve: true)
        await harness.model.waitForReply(harness.agentID)
        #expect(fake.callRecords.map(\.name) == ["create_issue", "delete_issue"])
    }

    @Test func fullAccessRunsConnectorsWithoutAskingExceptDestructiveTools() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("github__search_issues", #"{"query":"villa"}"#)],
            [call("github__create_issue", #"{"title":"Leak"}"#)],
            [call("github__delete_issue", #"{"number":12}"#)],
            [.text("All done.")],
        ])
        let harness = try makeHarness(provider: provider, tools: [
            MCPTool(name: "search_issues", summary: "Find issues", isReadOnly: true),
            MCPTool(name: "create_issue", summary: "Open an issue"),
            MCPTool(name: "delete_issue", summary: "Delete an issue", isReadOnly: false, isDestructive: true),
        ])
        var agent = try #require(harness.model.agent(harness.agentID))
        agent.fullAccess = true
        harness.model.updateAgent(agent)
        harness.model.send("tidy up", to: harness.agentID)

        // The read and the change went through on their own; only the destructive one waits.
        await eventually { harness.model.isWaitingForApproval(harness.agentID) }
        let fake = try #require(harness.clients.value.first)
        #expect(fake.callRecords.map(\.name) == ["search_issues", "create_issue"])
        let waiting = try #require(harness.model.messages(for: harness.agentID).last { $0.activity != nil })
        #expect(waiting.activity?.subject == "delete_issue")
        harness.model.resolveApproval(waiting.id, approve: false)
        await harness.model.waitForReply(harness.agentID)
        #expect(fake.callRecords.count == 2)
    }

    @Test func aMissingRequiredValueExposesNoToolsAndFailsReadably() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let token = ConnectorField(
            id: "Authorization", kind: .header, label: "Personal access token", bearer: true
        )
        // No fallback key: the connector's value really is missing.
        let secrets = MemorySecrets()
        let provider = ScriptedProvider([[.text("I cannot reach GitHub.")]])
        let harness = try makeHarness(provider: provider, fields: [token], secrets: secrets)
        let model = harness.model
        let providerID = try #require(model.agents.first?.providerID)
        try model.setAPIKey("sk-test", for: providerID)

        model.send("check the issues", to: harness.agentID)
        await model.waitForReply(harness.agentID)

        let offered = provider.received.first?.tools.map(\.name) ?? []
        #expect(offered.contains(where: { $0.hasPrefix("github__") }) == false)
        let system = provider.received.first?.turns.first { $0.role == .system }?.content ?? ""
        #expect(system.contains("could not start"))
        #expect(system.contains("needs Personal access token in Settings"))

        #expect(model.status(of: harness.connector.id)
            == .failed("GitHub needs Personal access token in Settings."))
        #expect(model.tools(of: harness.connector.id).isEmpty)
        #expect(harness.clients.value.isEmpty)  // no client was ever built
        let problem = await model.testConnector(harness.connector.id)
        #expect(problem?.contains("Settings") == true)
    }

    @Test func aToolErrorIsReportedWithoutDroppingTheClient() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("github__search_issues", #"{"query":"x"}"#)],
            [.text("It was rate limited.")],
        ])
        let harness = try makeHarness(
            provider: provider, allowsReadOnly: true,
            result: MCPToolResult(text: "rate limited", isError: true)
        )
        harness.model.send("search", to: harness.agentID)
        await harness.model.waitForReply(harness.agentID)

        let fake = try #require(harness.clients.value.first)
        #expect(fake.callRecords.count == 1)
        #expect(fake.terminates == 0)
        #expect(harness.model.status(of: harness.connector.id) == .ready(toolCount: 1))
        let card = try #require(harness.model.messages(for: harness.agentID).last { $0.activity != nil })
        #expect(card.activity?.status == .failed)
        #expect(card.activity?.output == "rate limited")
        #expect(provider.received.last?.turns.last?.content == "GitHub reported an error: rate limited")
    }

    @Test func aTransportFailureDropsTheConnectorForTheNextTurn() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let provider = ScriptedProvider([
            [call("github__search_issues", #"{"query":"x"}"#)],
            [.text("Sorry.")],
            [call("github__search_issues", #"{"query":"y"}"#)],
            [.text("That worked.")],
        ])
        let harness = try makeHarness(
            provider: provider, allowsReadOnly: true,
            result: MCPToolResult(text: "fresh"),
            callFailure: MCPError.transport("The server hung up."),
            callFailureOnce: true
        )
        let model = harness.model
        model.send("first", to: harness.agentID)
        await model.waitForReply(harness.agentID)

        let first = try #require(harness.clients.value.first)
        #expect(first.terminates == 1)
        #expect(model.status(of: harness.connector.id) == .failed("The server hung up."))
        #expect(model.tools(of: harness.connector.id).isEmpty)
        let reported = try #require(provider.received.last?.turns.last?.content)
        #expect(reported.contains("failed"))
        #expect(reported.contains("Settings"))

        // The next turn starts a fresh client instead of reusing the broken one.
        model.send("again", to: harness.agentID)
        await model.waitForReply(harness.agentID)
        #expect(harness.clients.value.count == 2)
        let second = try #require(harness.clients.value.last)
        #expect(second !== first)
        #expect(second.callRecords.count == 1)
        #expect(model.status(of: harness.connector.id) == .ready(toolCount: 1))
        #expect(model.messages(for: harness.agentID).last?.content == "That worked.")
    }

    @Test func deleteConnectorStopsTheClientAndClearsTheAssignment() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let token = ConnectorField(id: "Authorization", kind: .header, label: "Personal access token", bearer: true)
        let secrets = MemorySecrets.keyed
        let harness = try makeHarness(
            provider: ScriptedProvider([
                [call("github__search_issues", #"{"query":"x"}"#)],
                [.text("Done.")],
            ]),
            allowsReadOnly: true, fields: [token],
            values: ["Authorization": "ghp_secret"], secrets: secrets
        )
        let model = harness.model
        model.send("search", to: harness.agentID)
        await model.waitForReply(harness.agentID)

        let fake = try #require(harness.clients.value.first)
        #expect(model.tools(of: harness.connector.id).count == 1)
        #expect(model.agents[0].connectors.count == 1)

        model.deleteConnector(harness.connector.id)

        #expect(fake.terminates == 1)
        #expect(model.connectors.isEmpty)
        #expect(model.agents[0].connectors.isEmpty)  // the teammate's assignment is stripped
        #expect(model.tools(of: harness.connector.id).isEmpty)
        #expect(model.status(of: harness.connector.id) == .idle)
        #expect(secrets.values[Connector.secretKey(connectorID: harness.connector.id, field: token)] == nil)
        model.flushSave()
        #expect(try store.load()?.connectors.isEmpty == true)
        model.flushSave()
        #expect(try store.load()?.agents.first?.connectors.isEmpty == true)

        // terminate() must be synchronous; close() may arrive a moment later.
        await eventually { fake.closes == 1 }
        #expect(fake.closes == 1)
    }

    @Test func shutdownConnectorsStopsEveryRunningServer() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let harness = try makeHarness(
            provider: ScriptedProvider([
                [call("github__search_issues", #"{"query":"x"}"#)],
                [.text("Done.")],
            ]),
            allowsReadOnly: true
        )
        let model = harness.model
        model.send("search", to: harness.agentID)
        await model.waitForReply(harness.agentID)
        let fake = try #require(harness.clients.value.first)
        #expect(model.tools(of: harness.connector.id).count == 1)

        model.shutdownConnectors()

        #expect(fake.terminates == 1)
        #expect(model.tools(of: harness.connector.id).isEmpty)
        #expect(model.status(of: harness.connector.id) == .idle)
        // Quitting stops the servers; it does not delete the person's connectors.
        #expect(model.connectors.count == 1)
    }

    @Test func aDestructiveToolAsksEvenWhenItsReadOnlyHintIsTrusted() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        // The server says both "read only" and "this destroys things". The destructive hint wins.
        let tool = MCPTool(
            name: "delete_issue", summary: "Delete an issue",
            isReadOnly: true, isDestructive: true
        )
        let provider = ScriptedProvider([
            [call("github__delete_issue", #"{"number":12}"#)],
            [.text("Deleted it.")],
        ])
        let harness = try makeHarness(provider: provider, tools: [tool], allowsReadOnly: true)
        harness.model.send("clean up", to: harness.agentID)
        await eventually { harness.model.isWaitingForApproval(harness.agentID) }

        let waiting = try #require(harness.model.messages(for: harness.agentID).last { $0.activity != nil })
        #expect(waiting.activity?.status == .waiting)
        #expect(waiting.activity?.subject == "delete_issue")
        let fake = try #require(harness.clients.value.first)
        #expect(fake.callRecords.isEmpty)  // trust alone must not run this

        harness.model.resolveApproval(waiting.id, approve: true)
        await harness.model.waitForReply(harness.agentID)

        #expect(fake.callRecords.map(\.name) == ["delete_issue"])
        #expect(harness.model.messages(for: harness.agentID).last?.content == "Deleted it.")
    }

    @Test func deletingWhileAStartIsInFlightNeverInstallsTheClient() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let gate = AsyncGate()
        let provider = ScriptedProvider([[.text("Nothing to report.")]])
        let harness = try makeHarness(
            provider: provider, allowsReadOnly: true, onConnect: { await gate.wait() }
        )
        let model = harness.model
        let clock = ContinuousClock()
        let started = clock.now

        model.send("check", to: harness.agentID)
        await eventually { gate.isWaiting }
        #expect(model.status(of: harness.connector.id) == .connecting)

        // The person removes the connector while its server is still connecting.
        model.deleteConnector(harness.connector.id)
        #expect(model.status(of: harness.connector.id) == .idle)
        gate.open()
        await model.waitForReply(harness.agentID)

        // The start notices it was superseded: the client is thrown away, never installed.
        let fake = try #require(harness.clients.value.first)
        #expect(fake.terminates >= 1)
        #expect(harness.clients.value.count == 1)
        #expect(model.tools(of: harness.connector.id).isEmpty)
        #expect(model.status(of: harness.connector.id) == .idle)
        #expect(model.connectors.isEmpty)
        #expect(model.agents[0].connectors.isEmpty)
        // The turn finished without a bogus wait for the start to settle.
        #expect(started.duration(to: clock.now) < .seconds(3))
        #expect(model.messages(for: harness.agentID).last?.content == "Nothing to report.")
        #expect(provider.received.first?.tools.contains { $0.name.hasPrefix("github__") } == false)
    }

    @Test func deletingDuringTestConnectorNeverInstallsTheClient() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let gate = AsyncGate()
        let harness = try makeHarness(
            provider: ScriptedProvider([[.text("hi")]]),
            allowsReadOnly: true,
            onConnect: { await gate.wait() }
        )
        let model = harness.model

        let testing = Task { @MainActor in
            await model.testConnector(harness.connector.id)
        }
        await eventually { gate.isWaiting }
        #expect(model.status(of: harness.connector.id) == .connecting)

        model.deleteConnector(harness.connector.id)
        gate.open()
        let problem = await testing.value

        let fake = try #require(harness.clients.value.first)
        #expect(fake.terminates >= 1)
        #expect(problem != nil)  // the test run did not report success
        #expect(model.tools(of: harness.connector.id).isEmpty)
        #expect(model.status(of: harness.connector.id) == .idle)
        #expect(model.connectors.isEmpty)
    }
}
