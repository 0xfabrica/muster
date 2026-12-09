import Foundation

extension AppModel {
    /// A remote command tool with a distinct name and resource boundary from local Workspace tools.
    static let daytonaTool = ToolSpec(
        name: "daytona_computer",
        description: "Manage your own Daytona cloud computer, separate from your local Workspace. Use action=catalog to inspect available types and exact Mac model IDs, then action=list to see your computers. Creating, running commands on, and deleting a computer always asks the person in chat. Include platform, name and a short runtime for create; include model_id for Mac, cores for Linux; include computer_id and command for run; include computer_id for delete. Mac reservations are billed for a fixed 24 hours and cannot end early.",
        parameters: .object([
            "type": .string("object"),
            "properties": .object([
                "action": .object(["type": .string("string"), "enum": .array([.string("catalog"), .string("list"), .string("create"), .string("run"), .string("delete")])]),
                "platform": .object(["type": .string("string"), "enum": .array([.string("linux"), .string("macOS")])]),
                "name": .object(["type": .string("string")]),
                "computer_id": .object(["type": .string("string")]),
                "command": .object(["type": .string("string")]),
                "cores": .object(["type": .string("number"), "description": .string("Linux cores, in 0.5 increments; one core equals 2 vCPUs. Muster caps this at 4 cores.")]),
                "memory_mib": .object(["type": .string("integer"), "description": .string("Linux memory MiB; up to 16384.")]),
                "disk_mib": .object(["type": .string("integer"), "description": .string("Linux ephemeral disk MiB; up to 51200.")]),
                "timeout_hours": .object(["type": .string("integer"), "description": .string("Linux lifetime, 1 to 4 hours.")]),
                "model_id": .object(["type": .string("string"), "description": .string("Available Mac model ID from the catalog.")]),
            ]),
            "required": .array([.string("action")]),
        ])
    )

    /// The Computer panel can request the same approval flow without depending on the teammate's
    /// model being able to call tools.
    public func requestDaytonaComputer(for agentID: UUID, platform: DaytonaPlatform) async {
        guard let agent = agent(agentID) else { return }
        let result = await createDaytonaComputer(for: agent, platform: platform)
        append(ChatMessage(role: .assistant, content: result), to: agentID)
        save()
    }

    func pendingDaytonaSetupPlatform(for agentID: UUID) -> DaytonaPlatform? {
        guard !daytonaComputers.contains(where: { $0.agentID == agentID }),
              !conversations.conversation(for: agentID).messages.contains(where: {
                  $0.activity?.kind == .cloudComputer && $0.activity?.status == .waiting
              }) else { return nil }
        let messages = conversations.conversation(for: agentID).messages
        guard let latestUserIndex = messages.lastIndex(where: { $0.role == .user }) else { return nil }
        let latestText = messages[latestUserIndex].content
        if let explicit = Self.daytonaSetupPlatform(in: latestText) { return explicit }

        // Let a chat-only brain recover when the person follows up on the still-unresolved setup
        // request it just refused. Unrelated follow-up messages continue through the normal chat.
        let followup = latestText.lowercased()
        let refersToDaytona = ["daytona", "cloud computer", "cloud computing", "computadora en la nube"]
            .contains { followup.contains($0) }
        let retries = ["again", "try", "now", "prueba", "ahora", "sigue", "no deja", "y nada"]
            .contains { followup.contains($0) }
        guard refersToDaytona || retries,
              let requestIndex = messages[..<latestUserIndex].lastIndex(where: {
                  $0.role == .user && Self.daytonaSetupPlatform(in: $0.content) != nil
              }),
              messages[requestIndex...latestUserIndex].contains(where: { message in
                  message.role == .assistant && ["no tiene herramientas", "sin herramientas", "no tools"]
                      .contains { message.content.localizedCaseInsensitiveContains($0) }
              }) else { return nil }
        return Self.daytonaSetupPlatform(in: messages[requestIndex].content)
    }

    private static func daytonaSetupPlatform(in text: String) -> DaytonaPlatform? {
        let text = text.lowercased()
        let setup = ["set up", "setup", "create", "crear", "crea", "monta", "levanta", "configura", "prepara"]
            .contains { text.contains($0) }
        let computer = ["computer", "computadora", "máquina", "maquina", "daytona"]
            .contains { text.contains($0) }
        guard setup && computer else { return nil }
        return text.contains("macos") || text.contains("mac os") ? .macOS : .linux
    }

    func createDaytonaComputer(for agent: Agent, platform: DaytonaPlatform) async -> String {
        await waitForKeys()
        guard agent.daytonaEnabled else { return "Enable Daytona for \(agent.name) in Settings → Cloud computers first." }
        guard hasDaytonaAPIKey, let client = daytonaClient() else {
            return "Connect your Daytona project in Settings → Cloud computers before setting up a computer."
        }
        if daytonaSetupsInFlight.contains(agent.id) {
            return "A Daytona setup request for \(agent.name) is already waiting for your approval."
        }
        if let existing = daytonaComputers.first(where: { $0.agentID == agent.id }) {
            return "\(agent.name) already has the Daytona computer \(existing.name)."
        }
        daytonaSetupsInFlight.insert(agent.id)
        defer { daytonaSetupsInFlight.remove(agent.id) }

        do {
            let catalog = try await client.catalog()
            var arguments: [String: Any] = [
                "action": "create",
                "platform": platform.rawValue,
                "name": "\(agent.name) computer",
            ]
            if platform == .linux {
                guard catalog.cpu.cpuTypes.contains(where: \.available) else {
                    return "Daytona's current catalog has no available Linux compute types."
                }
                arguments["cores"] = 1.0
                arguments["memory_mib"] = 4_096
                arguments["disk_mib"] = 10_240
                arguments["timeout_hours"] = 2
            } else {
                guard let model = catalog.mac?.regions
                    .flatMap(\.models)
                    .first(where: { $0.available > 0 && $0.price != nil }) else {
                    return "Daytona has no available macOS model with a published price for this project."
                }
                arguments["model_id"] = model.id
            }
            let data = try JSONSerialization.data(withJSONObject: arguments)
            let call = ToolCall(
                id: UUID().uuidString, name: "daytona_computer",
                arguments: String(decoding: data, as: UTF8.self)
            )
            return await useDaytonaComputer(call, as: agent, trackFlight: false)
        } catch {
            return "Daytona could not load its current catalog: \(error.localizedDescription)"
        }
    }

    func useDaytonaComputer(_ call: ToolCall, as agent: Agent, trackFlight: Bool = true) async -> String {
        struct Arguments: Decodable {
            let action: String
            let platform: String?
            let name: String?
            let computerId: String?
            let command: String?
            let cores: Double?
            let memoryMib: Int?
            let diskMib: Int?
            let timeoutHours: Int?
            let modelId: String?
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let args = try? decoder.decode(Arguments.self, from: Data(call.arguments.utf8)) else {
            return "Invalid Daytona arguments."
        }
        guard let client = daytonaClient() else { return "Add your Daytona API key in Settings before using cloud computers." }
        guard agent.daytonaEnabled else { return "Enable Daytona for \(agent.name) in Settings → Cloud computers first." }

        switch args.action {
        case "catalog":
            do {
                let catalog = try await client.catalog()
                let linux = catalog.cpu.regions.map { "Linux \($0.id): default \($0.defaultType ?? $0.defaultArch) (CPU and memory billed by usage)." }
                let mac = catalog.mac?.regions.flatMap { region in
                    region.models.map { offer in
                        "macOS \(region.id): \(offer.model.name) [model_id=\(offer.id)] · \(offer.available) available · \(offer.price?.periodPrice ?? "price unavailable") per \(offer.price?.periodDescription ?? "reservation period")."
                    }
                } ?? []
                let macStatus = catalog.mac == nil ? ["macOS catalog: \(catalog.macAvailabilityMessage ?? "unavailable")"] : []
                return (linux + mac + macStatus + ["GPU: Daytona v2 create API is not available."]).joined(separator: "\n")
            } catch { return "Daytona could not load its catalog: \(error.localizedDescription)" }

        case "list":
            let owned = daytonaComputers.filter { $0.agentID == agent.id }
            guard !owned.isEmpty else { return "\(agent.name) has no Daytona computers. The local Workspace is unchanged." }
            return owned.map { "\($0.name) — \($0.platform.rawValue), \($0.status), id \($0.sandboxID), region \($0.regionID)" }.joined(separator: "\n")

        case "create":
            if trackFlight {
                if daytonaSetupsInFlight.contains(agent.id) {
                    return "A Daytona setup request for \(agent.name) is already in progress."
                }
                daytonaSetupsInFlight.insert(agent.id)
            }
            defer { if trackFlight { daytonaSetupsInFlight.remove(agent.id) } }
            if let existing = daytonaComputers.first(where: { $0.agentID == agent.id }) {
                return "\(agent.name) already has the Daytona computer \(existing.name) (\(existing.sandboxID)). Use it or remove it before creating another, so this teammate keeps one assigned computer."
            }
            let name = (args.name ?? "\(agent.name) computer").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 63 else { return "Choose a computer name up to 63 characters." }
            let sandboxName = DaytonaClient.sandboxName(from: name)
            guard let platform = DaytonaPlatform(rawValue: args.platform ?? "linux") else { return "Choose Linux or macOS." }
            let computer: DaytonaComputer
            var cost = ""
            do {
                switch platform {
                case .linux:
                    _ = try await client.catalog()
                    // Daytona bills and sizes Linux CPU in cores; each core is two vCPUs.
                    let cores = (min(max(args.cores ?? 1, 0.5), 4) * 2).rounded() / 2
                    let memory = min(max(args.memoryMib ?? 4_096, 1_024), 16_384)
                    let disk = min(max(args.diskMib ?? 10_240, 1_024), 51_200)
                    let hours = min(max(args.timeoutHours ?? 2, 1), 4)
                    // Public on-demand base rate: core means two vCPUs. Actual regional prices may be higher.
                    let hourly = cores * 0.0706 + (Double(memory) / 1_024) * 0.0113
                    cost = String(format: "Estimated base price: $%.3f/hour, up to $%.2f for %d hours; region adjustments may apply.", hourly, hourly * Double(hours), hours)
                    let card = Activity(kind: .cloudComputer, subject: "Create Linux computer \(name)", reason: "\(cost) Ephemeral disk: \(disk) MiB. It will be deleted after the runtime limit. This creates a paid Daytona resource.", app: "Daytona", arguments: "Linux · \(cores) cores (\(cores * 2) vCPU) · \(memory) MiB · \(hours)h")
                    guard let approval = await showCard(card, to: agent.id, asking: true) else { return "The person declined to create the Daytona computer." }
                    if let existing = daytonaComputers.first(where: { $0.agentID == agent.id }) {
                        settle(approval.id, of: agent.id, .failed, output: "\(agent.name) already has \(existing.name).")
                        return "\(agent.name) already has the Daytona computer \(existing.name) (\(existing.sandboxID))."
                    }
                    let result: DaytonaCreateResult
                    do { result = try await client.createLinux(name: sandboxName, cores: cores, memoryMiB: memory, diskMiB: disk, timeoutSeconds: hours * 3_600) }
                    catch { settle(approval.id, of: agent.id, .failed, output: error.localizedDescription); throw error }
                    rememberDaytonaAccessToken(from: result)
                    computer = DaytonaComputer(sandboxID: result.id, agentID: agent.id, name: name, platform: .linux, status: result.status, regionID: "earth", apiBaseURL: DaytonaClient.linuxBaseURL, toolboxURL: result.toolboxProxyUrl, createdAt: clock())
                    settle(approval.id, of: agent.id, .done, output: "Daytona status: \(result.status). \(cost)")
                case .macOS:
                    let catalog = try await client.catalog()
                    guard let apiBaseURL = catalog.macAPIBaseURL,
                          let region = catalog.mac?.regions.first(where: { region in
                        region.models.contains(where: { $0.id == args.modelId && $0.available > 0 })
                    }),
                          let model = region.models.first(where: { $0.id == args.modelId && $0.available > 0 }),
                          let price = model.price else { return "Choose an available macOS model from Settings; Daytona did not return an exact reservation price." }
                    cost = "Up to \(price.periodPrice) for \(price.periodDescription), based on this model. Daytona's create API buys the cheapest available Mac that fits these resources, so the final model and charge may be lower. The charge cannot be ended early; automatic renewal is off."
                    let size = model.model.defaultSize
                    let cores = size?.cpu ?? model.model.cores
                    let memory = size?.memory ?? model.model.memoryMib
                    let disk = size?.disk ?? model.model.diskMib
                    let card = Activity(kind: .cloudComputer, subject: "Reserve macOS computer \(name)", reason: "\(model.model.name). \(cost) This creates a paid Daytona resource.", app: "Daytona", arguments: "macOS · \(cores) cores · \(memory) MiB")
                    guard let approval = await showCard(card, to: agent.id, asking: true) else { return "The person declined to reserve the Mac." }
                    if let existing = daytonaComputers.first(where: { $0.agentID == agent.id }) {
                        settle(approval.id, of: agent.id, .failed, output: "\(agent.name) already has \(existing.name).")
                        return "\(agent.name) already has the Daytona computer \(existing.name) (\(existing.sandboxID))."
                    }
                    let result: DaytonaCreateResult
                    do { result = try await client.createMac(name: sandboxName, model: model, regionID: region.id, apiBaseURL: apiBaseURL, cores: cores, memoryMiB: memory, diskMiB: disk) }
                    catch { settle(approval.id, of: agent.id, .failed, output: error.localizedDescription); throw error }
                    rememberDaytonaAccessToken(from: result)
                    computer = DaytonaComputer(sandboxID: result.id, agentID: agent.id, name: name, platform: .macOS, status: result.status, regionID: region.id, apiBaseURL: apiBaseURL, toolboxURL: result.toolboxProxyUrl, createdAt: clock(), reservationID: result.reservationId)
                    settle(approval.id, of: agent.id, .done, output: "Daytona status: \(result.status). \(cost)")
                }
                saveDaytonaComputer(computer)
                return "Daytona accepted \(computer.platform.rawValue) computer \(computer.name) (\(computer.sandboxID)); current status: \(computer.status). It belongs to \(agent.name) and is separate from the local Workspace."
            } catch {
                return "Daytona could not create the computer: \(error.localizedDescription)"
            }

        case "run":
            guard let id = args.computerId, let computer = daytonaComputers.first(where: { $0.sandboxID == id && $0.agentID == agent.id }) else {
                return "That Daytona computer does not belong to \(agent.name). Use action=list to see its computers."
            }
            let command = args.command?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !command.isEmpty, command.count <= 8_000 else { return "Give a command up to 8,000 characters." }
            let card = Activity(kind: .cloudComputer, subject: "Run remote command: \(command)", reason: "This runs on the paid Daytona computer \(computer.name). It cannot access the local Workspace.", app: "Daytona", arguments: computer.platform.rawValue)
            guard let approval = await showCard(card, to: agent.id, asking: true) else { return "The person declined the remote command." }
            do {
                let token = try await sandboxAccessToken(for: computer, operations: ["toolbox:exec"])
                let result: DaytonaCommandResult
                do {
                    result = try await client.run(command, in: computer, accessToken: token, timeout: .seconds(60))
                } catch DaytonaError.http(401, _) {
                    clearDaytonaAccessTokens(for: computer.sandboxID)
                    let freshToken = try await sandboxAccessToken(for: computer, operations: ["toolbox:exec"])
                    result = try await client.run(command, in: computer, accessToken: freshToken, timeout: .seconds(60))
                }
                let output = String(result.output.prefix(8_000))
                settle(approval.id, of: agent.id, .done, output: output)
                return "\(result.isRunning ? "Still running" : "Finished, exit \(result.exitCode ?? -1)") on \(computer.name).\n\(output)"
            } catch { settle(approval.id, of: agent.id, .failed, output: error.localizedDescription); return "Daytona command failed: \(error.localizedDescription)" }

        case "delete":
            guard let id = args.computerId, let computer = daytonaComputers.first(where: { $0.sandboxID == id && $0.agentID == agent.id }) else {
                return "That Daytona computer does not belong to \(agent.name). Use action=list to see its computers."
            }
            let note = computer.platform == .macOS ? " The 24-hour Mac reservation charge remains even after deletion." : " Deletion stops further sandbox use."
            let card = Activity(kind: .cloudComputer, subject: "Delete Daytona computer \(computer.name)", reason: "This deletes its remote files and processes.\(note)", app: "Daytona", arguments: computer.sandboxID)
            guard let approval = await showCard(card, to: agent.id, asking: true) else { return "The person declined to delete the computer." }
            do {
                try await client.delete(computer)
                removeDaytonaComputer(computer.sandboxID)
                settle(approval.id, of: agent.id, .done, output: "Deleted.\(note)")
                return "Deleted \(computer.name)."
            } catch { settle(approval.id, of: agent.id, .failed, output: error.localizedDescription); return "Daytona could not delete the computer: \(error.localizedDescription)" }

        default: return "Choose list, create, run or delete."
        }
    }
}
