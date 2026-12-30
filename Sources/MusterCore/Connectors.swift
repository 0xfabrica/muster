import Foundation

// MARK: - A connector the person added

/// How Muster reaches an MCP server: a command it runs, or an https address it posts to.
public enum ConnectorTransport: Equatable, Sendable {
    case stdio(command: String, arguments: [String])
    case http(url: URL)

    /// One line for the list in Settings.
    public var summary: String {
        switch self {
        case let .stdio(command, arguments):
            ([command] + arguments).joined(separator: " ")
        case let .http(url):
            url.absoluteString
        }
    }

    public var symbol: String {
        switch self {
        case .stdio: "terminal"
        case .http: "network"
        }
    }
}

extension ConnectorTransport: Codable {
    private enum CodingKeys: String, CodingKey { case kind, command, arguments, url }
    private enum Kind: String, Codable { case stdio, http }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .stdio:
            self = .stdio(
                command: try container.decode(String.self, forKey: .command),
                arguments: try container.decodeIfPresent([String].self, forKey: .arguments) ?? []
            )
        case .http:
            self = .http(url: try container.decode(URL.self, forKey: .url))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .stdio(command, arguments):
            try container.encode(Kind.stdio, forKey: .kind)
            try container.encode(command, forKey: .command)
            try container.encode(arguments, forKey: .arguments)
        case let .http(url):
            try container.encode(Kind.http, forKey: .kind)
            try container.encode(url, forKey: .url)
        }
    }
}

/// A value a server needs to run: an environment variable, or an HTTP header.
/// The value itself never goes in `state.json`; it lives in the Keychain.
public struct ConnectorField: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case environment, header }

    /// The environment variable or header name.
    public var id: String
    public var kind: Kind
    public var label: String
    public var hint: String?
    public var required: Bool
    /// For a header: turn a bare token into `Bearer <token>`.
    public var bearer: Bool

    public init(
        id: String, kind: Kind, label: String, hint: String? = nil,
        required: Bool = true, bearer: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.label = label
        self.hint = hint
        self.required = required
        self.bearer = bearer
    }
}

public struct Connector: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    /// SF Symbol shown in Settings and on the activity card.
    public var symbol: String
    public var transport: ConnectorTransport
    /// The variables and headers this server needs; only their names live here.
    public var fields: [ConnectorField]
    public var enabled: Bool
    /// Which catalog entry it came from, if any.
    public var templateID: String?
    /// Connected by signing in through the browser (OAuth) rather than with pasted values.
    public var signIn: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        symbol: String = "puzzlepiece.extension",
        transport: ConnectorTransport,
        fields: [ConnectorField] = [],
        enabled: Bool = true,
        templateID: String? = nil,
        signIn: Bool = false
    ) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.transport = transport
        self.fields = fields
        self.enabled = enabled
        self.templateID = templateID
        self.signIn = signIn
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, symbol, transport, fields, enabled, templateID, signIn
    }

    /// A connector saved by a later version still opens: new fields get defaults.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        symbol = try container.decodeIfPresent(String.self, forKey: .symbol) ?? "puzzlepiece.extension"
        transport = try container.decode(ConnectorTransport.self, forKey: .transport)
        fields = try container.decodeIfPresent([ConnectorField].self, forKey: .fields) ?? []
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        templateID = try container.decodeIfPresent(String.self, forKey: .templateID)
        signIn = try container.decodeIfPresent(Bool.self, forKey: .signIn) ?? false
    }

    /// Keychain key for a signed-in connector's tokens.
    public static func tokensKey(connectorID: UUID) -> String {
        "connector.\(connectorID.uuidString).oauth"
    }

    /// The value name under which a signed-in connector's access token reaches its client.
    public static let accessTokenValue = "oauth.access_token"

    /// Keychain key for one of this connector's values.
    public static func secretKey(connectorID: UUID, field: ConnectorField) -> String {
        "connector.\(connectorID.uuidString).\(field.kind.rawValue).\(field.id)"
    }
}

/// Where a connector stands right now. Nothing is started until a teammate needs it.
public enum ConnectorStatus: Equatable, Sendable {
    case idle
    case connecting
    case ready(toolCount: Int)
    case failed(String)

    /// The problem, when there is one, for a quiet line in Settings.
    public var problem: String? {
        if case let .failed(problem) = self { return problem }
        return nil
    }

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

/// What one teammate may do with one connector.
public struct AgentConnector: Codable, Equatable, Sendable, Identifiable {
    public var connectorID: UUID
    /// Tools the server marks read-only run without a card. Everything else always asks.
    public var allowsReadOnly: Bool

    public init(connectorID: UUID, allowsReadOnly: Bool = false) {
        self.connectorID = connectorID
        self.allowsReadOnly = allowsReadOnly
    }

    public var id: UUID { connectorID }
}

// MARK: - Naming and approvals

/// A connector tool as the model calls it: `<connector>__<tool>`.
public struct ConnectorToolRef: Equatable, Sendable {
    public var connectorID: UUID
    public var connectorName: String
    public var toolName: String
    public var isReadOnly: Bool
    public var isDestructive: Bool

    public init(
        connectorID: UUID, connectorName: String, toolName: String,
        isReadOnly: Bool, isDestructive: Bool = false
    ) {
        self.connectorID = connectorID
        self.connectorName = connectorName
        self.toolName = toolName
        self.isReadOnly = isReadOnly
        self.isDestructive = isDestructive
    }
}

/// The extra tools one turn gets from its connectors, plus anything that failed to start.
public struct ConnectorToolset: Sendable {
    public var specs: [ToolSpec]
    public var mapping: [String: ConnectorToolRef]
    /// Lines for the system prompt: what is available, and what could not connect.
    public var notes: [String]
    /// In compact mode, each tool's full spec by exposed name, sent only when asked for.
    public var details: [String: ToolSpec]

    public var isEmpty: Bool { specs.isEmpty && notes.isEmpty }

    public static let empty = ConnectorToolset(specs: [], mapping: [:], notes: [])

    public init(specs: [ToolSpec], mapping: [String: ConnectorToolRef], notes: [String], details: [String: ToolSpec] = [:]) {
        self.specs = specs
        self.mapping = mapping
        self.notes = notes
        self.details = details
    }
}

public enum ConnectorTools {
    public static let maxNameLength = 64

    /// "GitHub MCP" → "github_mcp". Diacritics fold, so "Café" stays usable; providers only
    /// accept ASCII in a tool name.
    public static func slug(_ name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let mapped = folded.lowercased().map { character -> Character in
            guard character.isASCII, character.isLetter || character.isNumber else { return "_" }
            return character
        }
        let collapsed = String(mapped).replacingOccurrences(of: "_+", with: "_", options: .regularExpression)
        let trimmed = collapsed.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return trimmed.isEmpty ? "connector" : trimmed
    }

    /// Tool names the providers accept: `[A-Za-z0-9_-]{1,64}`.
    static func sanitized(_ name: String) -> String {
        let cleaned = name.map { character -> Character in
            guard character.isASCII else { return "_" }
            return character.isLetter || character.isNumber || character == "_" || character == "-"
                ? character
                : "_"
        }
        let joined = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return joined.isEmpty ? "tool" : joined
    }

    /// The name the model sees, cut to the provider limit. `attempt` adds a disambiguating
    /// suffix inside the limit, so a collision always changes the name.
    public static func exposedName(connectorSlug: String, tool: String, attempt: Int = 1) -> String {
        let suffix = attempt > 1 ? "_\(attempt)" : ""
        let slug = sanitized(connectorSlug)
        let maxPrefix = max(1, maxNameLength - 2 - suffix.count - 1)
        let prefix = String(slug.prefix(maxPrefix))
        let toolPart = sanitized(tool)
        let room = max(1, maxNameLength - prefix.count - 2 - suffix.count)
        return "\(prefix)__\(String(toolPart.prefix(room)))\(suffix)"
    }

    /// A turn's connector tools. `assigned` is one entry per connector the teammate may use.
    public static func build(
        assigned: [(connector: Connector, tools: [MCPTool])],
        notes: [String] = []
    ) -> ConnectorToolset {
        var specs: [ToolSpec] = []
        var mapping: [String: ConnectorToolRef] = [:]
        var used: Set<String> = []
        var slugs: Set<String> = []

        for entry in assigned {
            // Short enough that a disambiguating suffix survives the 64-character cut.
            let base = String(slug(entry.connector.name).prefix(40))
            var connectorSlug = base
            var suffix = 2
            while slugs.contains(connectorSlug) {
                connectorSlug = String(base.prefix(36)) + "_\(suffix)"
                suffix += 1
            }
            slugs.insert(connectorSlug)

            for tool in entry.tools {
                var exposed = exposedName(connectorSlug: connectorSlug, tool: tool.name)
                var attempt = 2
                while used.contains(exposed) {
                    // Bounded: each attempt shrinks the prefix and adds a suffix, so the name
                    // changes. The fallback only exists so a hostile catalog cannot spin.
                    if attempt > 100 {
                        exposed = "mcp__\(used.count)"
                        while used.contains(exposed) { exposed += "x" }
                        break
                    }
                    exposed = exposedName(connectorSlug: connectorSlug, tool: tool.name, attempt: attempt)
                    attempt += 1
                }
                used.insert(exposed)

                let summary = tool.summary.isEmpty
                    ? (tool.title ?? tool.name)
                    : tool.summary
                let prefix = entry.connector.name
                let description = "\(prefix): \(summary)".trimmingCharacters(in: .whitespaces)
                specs.append(ToolSpec(
                    name: exposed,
                    description: String(description.prefix(1_000)),
                    parameters: schema(for: tool)
                ))
                mapping[exposed] = ConnectorToolRef(
                    connectorID: entry.connector.id,
                    connectorName: entry.connector.name,
                    toolName: tool.name,
                    isReadOnly: tool.isReadOnly,
                    isDestructive: tool.isDestructive
                )
            }
        }

        var promptNotes: [String] = []
        if !assigned.isEmpty {
            let names = assigned.map(\.connector.name).joined(separator: ", ")
            promptNotes.append("Connected apps you can use with your tools: \(names).")
        }
        promptNotes += notes
        guard tokens(of: specs) > compactBudget else {
            return ConnectorToolset(specs: specs, mapping: mapping, notes: promptNotes)
        }
        // Too many to send with every answer: a one-line list in the instructions, the full
        // spec only for the tools the teammate asks about, and one tool to call any of them.
        var list = ["Connector tools, by name (ask connector_tool_details for a tool's arguments before its first use, then call it with use_connector_tool):"]
        for spec in specs {
            let line = spec.description.split(separator: "\n").first.map(String.init) ?? ""
            list.append("- \(spec.name): \(line.prefix(90))")
        }
        return ConnectorToolset(
            specs: [detailsTool, callTool],
            mapping: mapping,
            notes: promptNotes + [list.joined(separator: "\n")],
            details: Dictionary(uniqueKeysWithValues: specs.map { ($0.name, $0) })
        )
    }

    /// Past this many tokens of connector tools, they are offered compactly.
    public static let compactBudget = 1_500

    static func tokens(of specs: [ToolSpec]) -> Int {
        let encoder = JSONEncoder()
        return specs.reduce(0) { sum, spec in
            sum + (spec.name.count + spec.description.count + ((try? encoder.encode(spec.parameters))?.count ?? 0)) / 4
        }
    }

    public static let detailsTool = ToolSpec(
        name: "connector_tool_details",
        description: "Get the description and arguments of connector tools before using them.",
        parameters: .object([
            "type": .string("object"),
            "properties": .object([
                "tools": .object(["type": .string("array"), "items": .object(["type": .string("string")]),
                                  "description": .string("Tool names from the list in your instructions.")]),
            ]),
            "required": .array([.string("tools")]),
        ])
    )

    public static let callTool = ToolSpec(
        name: "use_connector_tool",
        description: "Call a connector tool by its name, with the arguments its details describe. It asks the person first like any tool that reaches out.",
        parameters: .object([
            "type": .string("object"),
            "properties": .object([
                "tool": .object(["type": .string("string"), "description": .string("The tool's name from the list.")]),
                "arguments": .object(["type": .string("object"), "description": .string("Its arguments.")]),
            ]),
            "required": .array([.string("tool")]),
        ])
    )

    /// Providers expect an object schema; some servers leave parts of it out.
    static func schema(for tool: MCPTool) -> JSONValue {
        var object = tool.inputSchema.objectValue ?? [:]
        if object["type"] == nil { object["type"] = .string("object") }
        if object["properties"] == nil { object["properties"] = .object([:]) }
        return .object(object)
    }

    /// Read-only tools may be trusted. Anything that writes, sends or deletes always asks.
    public static func needsApproval(isReadOnly: Bool, allowsReadOnly: Bool) -> Bool {
        !(isReadOnly && allowsReadOnly)
    }

    /// The same rules, plus the server's own warning that the tool destroys something: a
    /// destructive tool asks even when the connector is trusted for reads, and in full access,
    /// where every other call runs without asking (ADR 0006).
    public static func needsApproval(
        isReadOnly: Bool, isDestructive: Bool, allowsReadOnly: Bool, fullAccess: Bool = false
    ) -> Bool {
        if isDestructive { return true }
        if fullAccess { return false }
        return needsApproval(isReadOnly: isReadOnly, allowsReadOnly: allowsReadOnly)
    }

    /// An HTTP field name made of the characters the spec allows.
    public static func isValidHeaderName(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z0-9!#$%&'*+.^_`|~-]{1,100}$"#, options: .regularExpression) != nil
    }

    /// A POSIX environment variable name.
    public static func isValidEnvironmentName(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z_][A-Za-z0-9_]{0,100}$"#, options: .regularExpression) != nil
    }
}

// MARK: - The catalog

public enum ConnectorCategory: String, CaseIterable, Codable, Sendable {
    case productivity, communication, sales, research, design, developer, marketing, automation, files, health

    public var title: String {
        switch self {
        case .productivity: "Productivity"
        case .communication: "Communication"
        case .sales: "Sales and payments"
        case .research: "Search and research"
        case .design: "Design"
        case .developer: "Developer"
        case .marketing: "Marketing"
        case .automation: "Automation"
        case .files: "Files"
        case .health: "Health and fitness"
        }
    }
}

/// One entry in "Add connector": everything needed to create a working `Connector`.
public struct ConnectorTemplate: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var summary: String
    public var category: ConnectorCategory
    public var symbol: String
    public var transport: ConnectorTransport
    public var fields: [ConnectorField]
    /// What the person needs to know before adding it.
    public var note: String?
    /// The service's mark in the interface's brand set, when it has one.
    public var brand: String?
    /// Connected by signing in through the browser.
    public var signIn: Bool

    public init(
        id: String, name: String, summary: String, category: ConnectorCategory,
        symbol: String, transport: ConnectorTransport, fields: [ConnectorField] = [], note: String? = nil,
        brand: String? = nil, signIn: Bool = false
    ) {
        self.id = id
        self.brand = brand
        self.signIn = signIn
        self.name = name
        self.summary = summary
        self.category = category
        self.symbol = symbol
        self.transport = transport
        self.fields = fields
        self.note = note
    }

    /// A new connector from this entry, with `~` expanded to the person's home folder.
    public func makeConnector() -> Connector {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let expanded: ConnectorTransport = switch transport {
        case let .stdio(command, arguments):
            .stdio(
                command: command.replacingOccurrences(of: "~", with: home),
                arguments: arguments.map { $0.replacingOccurrences(of: "~", with: home) }
            )
        case let .http(url):
            .http(url: URL(string: url.absoluteString.replacingOccurrences(of: "~", with: home)) ?? url)
        }
        return Connector(
            name: name, symbol: symbol, transport: expanded,
            fields: fields, templateID: id, signIn: signIn
        )
    }
}

extension ConnectorCatalog {
    /// A connector added before its package was pinned runs whatever was published last. Give it
    /// the catalog's pinned package, keeping the person's other arguments; Playwright also gets
    /// the catalog's browser flags, which earlier versions of the catalog lacked.
    public static func pinned(_ connector: Connector) -> Connector {
        guard let id = connector.templateID, let template = template(id: id),
              case let .stdio(command, arguments) = connector.transport,
              case let .stdio(_, catalog) = template.transport,
              let package = catalog.first(where: { $0 != "-y" && !$0.hasPrefix("--") }),
              let index = arguments.firstIndex(where: { packageName($0) == packageName(package) }),
              arguments[index] != package
        else { return connector }
        var updated = arguments
        updated[index] = package
        if id == "playwright" {
            if !updated.contains("--browser") { updated += ["--browser", "chrome"] }
            for flag in ["--sandbox", "--isolated"] where !updated.contains(flag) { updated.append(flag) }
        }
        var result = connector
        result.transport = .stdio(command: command, arguments: updated)
        return result
    }

    /// "@scope/name@1.2.3" and "name@latest" without their version.
    static func packageName(_ argument: String) -> String {
        guard let at = argument.dropFirst().lastIndex(of: "@") else { return argument }
        return String(argument[..<at])
    }
}

public enum ConnectorCatalog {
    /// Servers you connect by signing in through the browser, then ones that take a token or
    /// no account. Each sign-in server was checked to offer registration and PKCE (spec 0001).
    public static let templates: [ConnectorTemplate] = [
        ConnectorTemplate(
            id: "stripe",
            name: "Stripe",
            summary: "Customers, payments, invoices and payment links.",
            category: .sales,
            symbol: "creditcard",
            transport: .http(url: URL(string: "https://mcp.stripe.com")!),
            note: "Stripe's hosted server. Anything that charges, refunds or sends asks you first.",
            brand: "stripe",
            signIn: true
        ),
        ConnectorTemplate(
            id: "paypal",
            name: "PayPal",
            summary: "Invoices, orders, disputes and transactions.",
            category: .sales,
            symbol: "creditcard.circle",
            transport: .http(url: URL(string: "https://mcp.paypal.com/mcp")!),
            note: "Connect opens PayPal's own sign-in page in your browser; no keys to copy.",
            brand: "paypal",
            signIn: true
        ),
        ConnectorTemplate(
            id: "square",
            name: "Square",
            summary: "Payments, orders, catalog and customers.",
            category: .sales,
            symbol: "square.grid.3x3",
            transport: .http(url: URL(string: "https://mcp.squareup.com/mcp")!),
            note: "Connect opens Square's own sign-in page in your browser; no keys to copy.",
            brand: "square",
            signIn: true
        ),
        ConnectorTemplate(
            id: "intercom",
            name: "Intercom",
            summary: "Conversations and contacts from your support inbox.",
            category: .communication,
            symbol: "bubble.left.and.text.bubble.right",
            transport: .http(url: URL(string: "https://mcp.intercom.com/mcp")!),
            note: "Connect opens Intercom's own sign-in page in your browser; no keys to copy.",
            brand: "intercom",
            signIn: true
        ),
        ConnectorTemplate(
            id: "notion",
            name: "Notion",
            summary: "Search pages, read databases and update them.",
            category: .productivity,
            symbol: "doc.text",
            transport: .http(url: URL(string: "https://mcp.notion.com/mcp")!),
            note: "Notion's hosted server: you pick the pages and databases it may see when you connect.",
            brand: "notion",
            signIn: true
        ),
        ConnectorTemplate(
            id: "linear",
            name: "Linear",
            summary: "Issues, projects and cycles.",
            category: .productivity,
            symbol: "checklist",
            transport: .http(url: URL(string: "https://mcp.linear.app/mcp")!),
            note: "Connect opens Linear's own sign-in page in your browser; no keys to copy.",
            brand: "linear",
            signIn: true
        ),
        ConnectorTemplate(
            id: "monday",
            name: "monday.com",
            summary: "Boards, items and updates.",
            category: .productivity,
            symbol: "rectangle.grid.1x2",
            transport: .http(url: URL(string: "https://mcp.monday.com/mcp")!),
            note: "Connect opens monday.com's own sign-in page in your browser; no keys to copy.",
            signIn: true
        ),
        ConnectorTemplate(
            id: "figma",
            name: "Figma",
            summary: "Read frames, layers and styles to build from a design.",
            category: .design,
            symbol: "paintbrush.pointed",
            transport: .http(url: URL(string: "https://mcp.figma.com/mcp")!),
            note: "Connect opens Figma's own sign-in page in your browser; no keys to copy.",
            brand: "figma",
            signIn: true
        ),
        ConnectorTemplate(
            id: "canva",
            name: "Canva",
            summary: "Find, create and export designs, decks, social kits and canvases.",
            category: .design,
            symbol: "paintpalette",
            transport: .http(url: URL(string: "https://mcp.canva.com/mcp")!),
            note: "Connect opens Canva's own sign-in page in your browser; no keys to copy.",
            brand: "canva",
            signIn: true
        ),
        ConnectorTemplate(
            id: "higgsfield",
            name: "Higgsfield",
            summary: "Generate images and videos with Higgsfield's models.",
            category: .design,
            symbol: "wand.and.stars",
            transport: .http(url: URL(string: "https://mcp.higgsfield.ai/mcp")!),
            note: "Connect opens Higgsfield's own sign-in page in your browser; no keys to copy. Generations use your Higgsfield credits.",
            signIn: true
        ),
        ConnectorTemplate(
            id: "picsart",
            name: "Picsart",
            summary: "Generate and edit images, videos and audio across Veo, Kling, Seedance and Flux.",
            category: .design,
            symbol: "film.stack",
            transport: .http(url: URL(string: "https://api.picsart.com/gen-ai/mcp")!),
            note: "Connect opens Picsart's own sign-in page in your browser; no keys to copy. Generations use your Picsart credits.",
            signIn: true
        ),
        ConnectorTemplate(
            id: "fal",
            name: "fal.ai",
            summary: "Run image, video and audio generation models on fal.ai (Kling, Veo, Wan, Flux).",
            category: .design,
            symbol: "sparkles.tv",
            transport: .http(url: URL(string: "https://mcp.fal.ai/mcp")!),
            note: "Connect opens fal.ai's own sign-in page in your browser; no keys to copy. Runs bill to your fal.ai balance.",
            signIn: true
        ),
        ConnectorTemplate(
            id: "webflow",
            name: "Webflow",
            summary: "Sites, pages and CMS collections.",
            category: .design,
            symbol: "globe",
            transport: .http(url: URL(string: "https://mcp.webflow.com/mcp")!),
            note: "Connect opens Webflow's own sign-in page in your browser; no keys to copy.",
            brand: "webflow",
            signIn: true
        ),
        ConnectorTemplate(
            id: "supabase",
            name: "Supabase",
            summary: "Tables, SQL, logs and docs for your projects.",
            category: .developer,
            symbol: "cylinder.split.1x2",
            transport: .http(url: URL(string: "https://mcp.supabase.com/mcp")!),
            note: "Connect opens Supabase's own sign-in page in your browser; no keys to copy.",
            brand: "supabase",
            signIn: true
        ),
        ConnectorTemplate(
            id: "sentry",
            name: "Sentry",
            summary: "Issues, stack traces and releases from your projects.",
            category: .developer,
            symbol: "exclamationmark.triangle",
            transport: .http(url: URL(string: "https://mcp.sentry.dev/mcp")!),
            note: "Connect opens Sentry's own sign-in page in your browser; no keys to copy.",
            brand: "sentry",
            signIn: true
        ),
        ConnectorTemplate(
            id: "vercel",
            name: "Vercel",
            summary: "Projects, deployments and their logs.",
            category: .developer,
            symbol: "triangle",
            transport: .http(url: URL(string: "https://mcp.vercel.com")!),
            note: "Connect opens Vercel's own sign-in page in your browser; no keys to copy.",
            brand: "vercel",
            signIn: true
        ),
        ConnectorTemplate(
            id: "cloudflare",
            name: "Cloudflare",
            summary: "Workers, DNS, logs and docs for your account.",
            category: .developer,
            symbol: "cloud",
            transport: .http(url: URL(string: "https://mcp.cloudflare.com/mcp")!),
            note: "Connect opens Cloudflare's own sign-in page in your browser; no keys to copy.",
            brand: "cloudflare",
            signIn: true
        ),
        ConnectorTemplate(
            id: "n8n",
            name: "n8n",
            summary: "Search, inspect and run the workflows you expose to MCP.",
            category: .automation,
            symbol: "point.3.connected.trianglepath.dotted",
            transport: .http(url: URL(string: "https://your-instance.app.n8n.cloud/mcp-server/http")!),
            fields: [ConnectorField(
                id: "Authorization", kind: .header, label: "MCP access token",
                hint: "In n8n, Settings ▸ Instance-level MCP: turn it on and copy the access token.", bearer: true
            )],
            note: "Your own n8n, cloud or self-hosted: set Address to your instance followed by /mcp-server/http. A teammate sees only the workflows you enable for MCP there.",
            brand: "n8n"
        ),
        ConnectorTemplate(
            id: "github",
            name: "GitHub",
            summary: "Issues, pull requests, code and Actions, through GitHub's hosted server.",
            category: .developer,
            symbol: "chevron.left.forwardslash.chevron.right",
            transport: .http(url: URL(string: "https://api.githubcopilot.com/mcp/")!),
            fields: [ConnectorField(
                id: "Authorization", kind: .header, label: "Personal access token",
                hint: "A fine-grained token with the repositories you want it to see.", bearer: true
            )],
            note: "Uses the remote GitHub MCP server. Read tools need no scopes beyond the token's own.",
            brand: "github"
        ),
        ConnectorTemplate(
            id: "filesystem",
            name: "Files",
            summary: "Read and write a folder of your choice.",
            category: .files,
            symbol: "folder",
            transport: .stdio(
                command: "npx",
                arguments: ["-y", "@modelcontextprotocol/server-filesystem@1.0.0", "~/Documents"]
            ),
            note: "Starts with ~/Documents; change the folder after adding it."
        ),
        ConnectorTemplate(
            id: "playwright",
            name: "Playwright",
            summary: "Drives a browser: open pages, click, fill forms and read them.",
            category: .developer,
            symbol: "safari",
            // Your own Chrome (kept up to date, unlike a bundled build), its sandbox on, and a
            // profile in memory: pages never see your logins. Not a fence by itself: every
            // action asks, unless the teammate is in full access.
            transport: .stdio(command: "npx", arguments: [
                "-y", "@playwright/mcp@0.0.83", "--browser", "chrome", "--sandbox", "--isolated",
            ]),
            note: "Uses your Chrome with its sandbox on and a fresh profile, so it never sees your logins. Every browser action asks you first, unless the teammate has full access.",
            brand: "playwright"
        ),
        ConnectorTemplate(
            id: "shopify",
            name: "Shopify",
            summary: "Shopify's own developer docs server: themes, Liquid, Polaris and the APIs.",
            category: .developer,
            symbol: "cart",
            transport: .stdio(command: "npx", arguments: ["-y", "@shopify/dev-mcp@1.17.0"]),
            note: "Reads Shopify's documentation; it does not touch your store.",
            brand: "shopify"
        ),
        ConnectorTemplate(
            id: "slack",
            name: "Slack",
            summary: "Read channels and threads; post only if you allow it.",
            category: .communication,
            symbol: "number",
            transport: .stdio(
                command: "npx",
                arguments: ["-y", "slack-mcp-server@1.3.0", "--transport", "stdio"]
            ),
            fields: [ConnectorField(
                id: "SLACK_MCP_XOXP_TOKEN", kind: .environment, label: "Slack user token (xoxp-…)",
                hint: "From a Slack app you install in your workspace. Posting is off until you turn it on in the server's settings."
            )],
            note: "A community server, not Slack's hosted one. It reads with your token; writes are disabled by default.",
            brand: "slack"
        ),
        ConnectorTemplate(
            id: "resend",
            name: "Resend",
            summary: "Send transactional email, and manage domains, contacts and broadcasts.",
            category: .communication,
            symbol: "paperplane",
            transport: .http(url: URL(string: "https://mcp.resend.com/mcp")!),
            fields: [ConnectorField(
                id: "Authorization", kind: .header, label: "API key",
                hint: "From resend.com/api-keys; starts with re_. A sending-only key is enough to send.", bearer: true
            )],
            note: "Resend's hosted server. Sending an email leaves the Mac, so it asks you first, every time.",
            brand: "resend"
        ),
        ConnectorTemplate(
            id: "airtable",
            name: "Airtable",
            summary: "Read and update bases, tables and records.",
            category: .productivity,
            symbol: "tablecells",
            transport: .http(url: URL(string: "https://mcp.airtable.com/mcp")!),
            note: "Airtable's hosted server: you pick the bases it may see when you connect, in your browser.",
            brand: "airtable",
            signIn: true
        ),
        ConnectorTemplate(
            id: "hubspot",
            name: "HubSpot",
            summary: "Contacts, companies, deals and notes in your CRM.",
            category: .sales,
            symbol: "person.2",
            transport: .stdio(command: "npx", arguments: ["-y", "@hubspot/mcp-server@0.4.0"]),
            fields: [ConnectorField(
                id: "PRIVATE_APP_ACCESS_TOKEN", kind: .environment, label: "Private app token",
                hint: "From a private app in HubSpot's settings, with the CRM scopes you want to allow."
            )],
            note: "HubSpot's own server, still in beta.",
            brand: "hubspot"
        ),
        ConnectorTemplate(
            id: "twenty",
            name: "Twenty",
            summary: "Companies, people, opportunities and notes in your CRM.",
            category: .sales,
            symbol: "building.2",
            transport: .stdio(
                command: "npx",
                arguments: ["-y", "twentycrm-mcp@0.1.1"]
            ),
            fields: [
                ConnectorField(
                    id: "TWENTY_API_KEY", kind: .environment, label: "API key",
                    hint: "Settings ▸ API & Webhooks ▸ Create key in Twenty."
                ),
                ConnectorField(
                    id: "TWENTY_API_URL", kind: .environment, label: "REST address",
                    hint: "https://api.twenty.com/rest for Twenty Cloud, or https://your-domain/rest when self-hosted."
                ),
            ],
            note: "Runs on your own key. It can write to the core objects; deletes stay off unless you turn them on."
        ),
        ConnectorTemplate(
            id: "brave-search",
            name: "Brave Search",
            summary: "Web, news and image search with fresh results.",
            category: .research,
            symbol: "magnifyingglass",
            transport: .stdio(
                command: "npx",
                arguments: ["-y", "@brave/brave-search-mcp-server@2.1.4", "--transport", "stdio"]
            ),
            fields: [ConnectorField(
                id: "BRAVE_API_KEY", kind: .environment, label: "API key",
                hint: "From the Brave Search API dashboard; the free plan is enough to start."
            )],
            note: "Searches are read-only, so a teammate you trust can run them without asking.",
            brand: "brave"
        ),
        ConnectorTemplate(
            id: "firecrawl",
            name: "Firecrawl",
            summary: "Scrape, crawl, map and search websites into clean markdown and structured data.",
            category: .research,
            symbol: "flame",
            transport: .http(url: URL(string: "https://mcp.firecrawl.dev/v2/mcp-oauth")!),
            note: "Firecrawl's hosted server: Connect opens Firecrawl sign-in in your browser, with no Node or API key to copy.",
            brand: "firecrawl",
            signIn: true
        ),
        ConnectorTemplate(
            id: "firecrawl-api",
            name: "Firecrawl (API key)",
            summary: "Hosted Firecrawl scraping, crawling and web search using an API key.",
            category: .research,
            symbol: "flame",
            transport: .http(url: URL(string: "https://mcp.firecrawl.dev/v2/mcp")!),
            fields: [ConnectorField(
                id: "Authorization", kind: .header, label: "API key",
                hint: "From firecrawl.dev/app/api-keys; starts with fc-.", bearer: true
            )],
            note: "Firecrawl's hosted HTTP server with your API key, no Node or browser sign-in needed.",
            brand: "firecrawl"
        ),
        ConnectorTemplate(
            id: "huggingface",
            name: "Hugging Face",
            summary: "Find models, datasets, Spaces and papers on the Hub.",
            category: .research,
            symbol: "cube.transparent",
            transport: .http(url: URL(string: "https://huggingface.co/mcp")!),
            note: "Hugging Face's hosted server, with your account signed in through the browser. Searches only read, so a teammate you trust can run them without asking.",
            brand: "huggingface",
            signIn: true
        ),
        ConnectorTemplate(
            id: "context7",
            name: "Context7",
            summary: "Current docs and examples for libraries and frameworks.",
            category: .developer,
            symbol: "books.vertical",
            transport: .stdio(command: "npx", arguments: ["-y", "@upstash/context7-mcp@4.4.2"]),
            note: "Needs no account for light use."
        ),
        ConnectorTemplate(
            id: "strava",
            name: "Strava",
            summary: "Runs, rides, workouts, training stats, segments and routes.",
            category: .health,
            symbol: "figure.run",
            transport: .stdio(command: "npx", arguments: ["-y", "@r-huijts/strava-mcp-server@1.5.0"]),
            fields: [
                ConnectorField(
                    id: "STRAVA_CLIENT_ID", kind: .environment, label: "Client ID",
                    hint: "From strava.com/settings/api."
                ),
                ConnectorField(
                    id: "STRAVA_CLIENT_SECRET", kind: .environment, label: "Client secret",
                    hint: "From your Strava API application settings."
                ),
                ConnectorField(
                    id: "STRAVA_ACCESS_TOKEN", kind: .environment, label: "Access token",
                    hint: "Your Strava OAuth access token."
                ),
                ConnectorField(
                    id: "STRAVA_REFRESH_TOKEN", kind: .environment, label: "Refresh token",
                    hint: "Used to renew the access token automatically when it expires."
                ),
            ],
            note: "A community server using your own Strava API app. Credentials stay in your Keychain.",
            brand: "strava"
        ),
    ]

    /// Servers people ask for that Muster cannot connect yet. Google's apps sign in from Settings,
    /// with a client the person creates. Jira still has no registration Muster can use.
    public static let upcoming: [UpcomingConnector] = [
        UpcomingConnector(id: "jira", name: "Jira", summary: "Issues and boards in Atlassian.",
                          category: .productivity, symbol: "square.stack.3d.up", brand: "jira"),
    ]

    public static func template(id: String) -> ConnectorTemplate? {
        templates.first { $0.id == id }
    }

    public static func templates(in category: ConnectorCategory) -> [ConnectorTemplate] {
        templates.filter { $0.category == category }
    }

    /// Templates matching a search in their name, summary or category.
    public static func search(_ query: String) -> [ConnectorTemplate] {
        templates.filter { matches(query, name: $0.name, summary: $0.summary, category: $0.category) }
    }

    public static func searchUpcoming(_ query: String) -> [UpcomingConnector] {
        upcoming.filter { matches(query, name: $0.name, summary: $0.summary, category: $0.category) }
    }

    private static func matches(_ query: String, name: String, summary: String, category: ConnectorCategory) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        return name.localizedCaseInsensitiveContains(needle)
            || summary.localizedCaseInsensitiveContains(needle)
            || category.title.localizedCaseInsensitiveContains(needle)
    }
}

/// A catalog entry that waits for OAuth: shown, never added.
public struct UpcomingConnector: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var summary: String
    public var category: ConnectorCategory
    public var symbol: String
    public var brand: String?
}
