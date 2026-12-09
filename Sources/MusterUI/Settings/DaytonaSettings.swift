import MusterCore
import SwiftUI

/// Cloud computers powered by Daytona: project key, active sandboxes, per-teammate access,
/// and live compute/reservation catalog, styled to match macOS System Settings.
struct DaytonaSettings: View {
    @Environment(AppModel.self) private var model
    @State private var key = ""
    @State private var catalog: DaytonaCatalog?
    @State private var loading = false
    @State private var problem: String?
    @State private var connected = false
    @FocusState private var keyFocused: Bool

    private var allEnabled: Bool {
        !model.agents.isEmpty && model.agents.allSatisfy(\.daytonaEnabled)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                projectSection

                if !model.daytonaComputers.isEmpty {
                    activeComputersSection
                }

                if !model.agents.isEmpty {
                    teammatesSection
                }

                if let catalog {
                    linuxCatalogSection(catalog.cpu)
                    macCatalogSection(catalog)
                }

                SettingsLabeledGroup(
                    "GPU computers",
                    detail: "Daytona's v2 GPU sandbox create API is not available yet."
                ) {
                    HStack(spacing: 12) {
                        Image(systemName: "cpu")
                            .font(Theme.Glyph.service)
                            .foregroundStyle(Theme.tertiary)
                            .frame(width: 28, height: 28)
                            .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        Text("Unavailable until Daytona publishes a v2 GPU create endpoint.")
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.hidden)
    }

    // MARK: - Project connection

    private var projectSection: some View {
        SettingsLabeledGroup(
            "Daytona project",
            detail: "In Daytona Dashboard → Project API keys → Create API Key (Full Access or Sandboxes). Keys start with dtn_ and stay in macOS Keychain; cloud computers belong to one teammate and never replace its local Workspace."
        ) {
            HStack(spacing: 12) {
                Image(systemName: model.hasDaytonaAPIKey ? "cloud.fill" : "cloud")
                    .font(Theme.Glyph.service)
                    .foregroundStyle(connected ? Theme.tint(.sage) : model.hasDaytonaAPIKey ? Theme.text : Theme.secondary)
                    .frame(width: 32, height: 32)
                    .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(connected ? "Connected to Daytona" : model.hasDaytonaAPIKey ? "Project key saved" : "Daytona API key")
                        .font(Theme.settingTitle)
                        .foregroundStyle(Theme.text)
                    HStack(spacing: 6) {
                        if loading {
                            ProgressView().controlSize(.mini)
                        } else {
                            Circle()
                                .fill(statusTint)
                                .frame(width: 6, height: 6)
                        }
                        Text(statusSummary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .font(Theme.rowDetail)
                    .foregroundStyle(connected ? Theme.tint(.sage) : problem != nil ? Theme.danger : Theme.secondary)
                }
                Spacer(minLength: 8)
                Button(loading ? "Loading…" : "Load catalog") { loadCatalog() }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(loading || !model.hasDaytonaAPIKey)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            SettingsHairline()

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    SecureField(
                        model.hasDaytonaAPIKey ? "Saved in Keychain — paste a new key to replace it" : "Paste your Daytona v2 project API key",
                        text: $key
                    )
                    .textFieldStyle(.plain)
                    .font(Theme.body)
                    .focused($keyFocused)
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(keyFocused ? Theme.focusRing : Theme.hairlineStrong, lineWidth: 1)
                    }
                    .animation(Theme.quick, value: keyFocused)
                    .onSubmit(saveKey)

                    Button("Save", action: saveKey)
                        .buttonStyle(PrimaryButtonStyle())
                        .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                HStack(spacing: 14) {
                    Link(destination: URL(string: "https://app.daytona.com/dashboard/keys")!) {
                        Label("Create a Project API key", systemImage: "arrow.up.forward.square")
                    }
                    .buttonStyle(.textLink)

                    if model.hasDaytonaAPIKey {
                        Button("Remove key", role: .destructive) {
                            model.removeDaytonaAPIKey()
                            key = ""
                            catalog = nil
                            connected = false
                            problem = nil
                        }
                        .buttonStyle(.quiet)
                        .font(Theme.control)
                        .foregroundStyle(Theme.danger)
                    }
                    Spacer()
                }

                if let problem {
                    Text(problem)
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.danger)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                } else if connected {
                    Text("Prices below are provider estimates and may change before a computer is created.")
                        .font(Theme.smallDetail)
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Use the Project API keys tab (not Organization API keys). Full Access or Sandboxes permissions include sandbox access.")
                        .font(Theme.smallDetail)
                        .foregroundStyle(Theme.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
        }
    }

    private var statusTint: Color {
        if problem != nil { return Theme.danger }
        if connected { return Theme.tint(.sage) }
        return model.hasDaytonaAPIKey ? Theme.secondary : Theme.tertiary
    }

    private var statusSummary: String {
        if loading { return "Loading catalog…" }
        if connected {
            let count = model.daytonaComputers.count
            return count == 0 ? "Catalog loaded" : count == 1 ? "Catalog loaded · 1 active computer" : "Catalog loaded · \(count) active computers"
        }
        if let problem { return problem }
        return model.hasDaytonaAPIKey ? "Key saved in Keychain" : "No key yet"
    }

    // MARK: - Active computers

    private var activeComputersSection: some View {
        SettingsLabeledGroup(
            "Active computers",
            detail: "Dedicated cloud sandboxes assigned to teammates. Open a teammate's Computer tab to view its screen."
        ) {
            ForEach(model.daytonaComputers) { computer in
                if computer.id != model.daytonaComputers.first?.id { SettingsHairline() }
                let owner = model.agent(computer.agentID)
                HStack(spacing: 12) {
                    if let owner {
                        AgentAvatar(agent: owner, size: 28, gaze: .zero)
                    } else {
                        Image(systemName: computer.platform == .macOS ? "laptopcomputer" : "terminal")
                            .font(Theme.Glyph.service)
                            .foregroundStyle(Theme.secondary)
                            .frame(width: 28, height: 28)
                            .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(computer.name)
                                .font(Theme.rowTitle)
                                .foregroundStyle(Theme.text)
                                .lineLimit(1)
                            if let owner {
                                Text(owner.name)
                                    .font(Theme.tag)
                                    .foregroundStyle(Theme.secondary)
                                    .padding(.horizontal, 6)
                                    .frame(height: 18)
                                    .background(Theme.hairline, in: Capsule())
                            }
                        }
                        Text("\(computer.platform == .macOS ? "macOS" : "Linux") · \(computer.regionID) · \(computer.sandboxID)")
                            .font(Theme.codeCaption)
                            .foregroundStyle(Theme.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    ComputerStatusPill(status: computer.status)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
            }
        }
    }

    // MARK: - Teammates

    private var teammatesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Teammates")
                        .font(Theme.settingTitle)
                        .foregroundStyle(Theme.text)
                    Text("Choose which teammates can manage their own Daytona computer. Creating, running commands and deleting always ask in chat.")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button(allEnabled ? "Disable all" : "Enable all") {
                    let target = !allEnabled
                    for agent in model.agents where agent.daytonaEnabled != target {
                        var changed = agent
                        changed.daytonaEnabled = target
                        model.updateAgent(changed)
                    }
                }
                .buttonStyle(.pill)
            }
            .padding(.leading, 2)

            SettingsGroup {
                ForEach(model.agents) { agent in
                    if agent.id != model.agents.first?.id { SettingsHairline() }
                    let assigned = model.daytonaComputers.first { $0.agentID == agent.id }
                    HStack(spacing: 12) {
                        AgentAvatar(agent: agent, size: 26, gaze: .zero)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(agent.name)
                                    .font(Theme.rowTitle)
                                    .foregroundStyle(Theme.text)
                                    .lineLimit(1)
                                if let assigned {
                                    ComputerStatusPill(status: assigned.status, platform: assigned.platform)
                                }
                            }
                            Text(agent.role.isEmpty ? ModelName.display(agent.model) : agent.role)
                                .font(Theme.rowDetail)
                                .foregroundStyle(Theme.secondary)
                                .lineLimit(1)
                            if !model.offersTools(to: agent) {
                                Text("Chat-only brain · setup asks approval; running commands from chat needs a brain with tools")
                                    .font(Theme.smallDetail)
                                    .foregroundStyle(Theme.tertiary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 12)
                        Toggle("", isOn: assignmentBinding(for: agent))
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .labelsHidden()
                            .accessibilityLabel("Allow Daytona computer for \(agent.name)")
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                }
            }
        }
    }

    // MARK: - Catalog

    private func linuxCatalogSection(_ cpu: DaytonaCPUCatalog) -> some View {
        let types = cpu.cpuTypes.filter(\.available)
        return SettingsLabeledGroup(
            "Linux compute",
            detail: "Published on-demand base rates: $0.0706 per CPU core-hour, $0.0113 per GiB-hour RAM, $0 ephemeral disk. Actual regional prices may vary; the approval card shows an estimate."
        ) {
            if types.isEmpty {
                Text("No available Linux compute types returned.")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            } else {
                ForEach(types) { item in
                    if item.id != types.first?.id { SettingsHairline() }
                    HStack(spacing: 12) {
                        Image(systemName: "terminal")
                            .font(Theme.Glyph.panelRow)
                            .foregroundStyle(Theme.secondary)
                            .frame(width: 20)
                        Text(item.name)
                            .font(Theme.rowTitle)
                            .foregroundStyle(Theme.text)
                        Spacer(minLength: 8)
                        Text(item.cpuArch)
                            .font(Theme.codeCaption)
                            .foregroundStyle(Theme.secondary)
                            .padding(.horizontal, 7)
                            .frame(height: 20)
                            .background(Theme.canvas, in: Capsule())
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                }
            }
        }
    }

    @ViewBuilder
    private func macCatalogSection(_ catalog: DaytonaCatalog) -> some View {
        if let mac = catalog.mac {
            let offers = mac.regions.flatMap(\.models)
            SettingsLabeledGroup(
                "macOS reservations",
                detail: "A Mac reservation is charged for the full fixed period even if deleted early. Muster always turns automatic renewal off."
            ) {
                ForEach(offers) { offer in
                    if offer.id != offers.first?.id { SettingsHairline() }
                    HStack(alignment: .center, spacing: 12) {
                        Image(systemName: "laptopcomputer")
                            .font(Theme.Glyph.panelRow)
                            .foregroundStyle(Theme.secondary)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(offer.model.name)
                                .font(Theme.rowTitle)
                                .foregroundStyle(Theme.text)
                            Text("\(offer.available) available · \(offer.model.cores) cores · \(offer.model.memoryMib / 1_024) GiB RAM")
                                .font(Theme.rowDetail)
                                .foregroundStyle(Theme.secondary)
                                .monospacedDigit()
                        }
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(offer.price?.periodPrice ?? "Price unavailable")
                                .font(Theme.rowTitle)
                                .foregroundStyle(Theme.text)
                                .monospacedDigit()
                            if let price = offer.price {
                                Text("\(price.periodDescription) · \(price.hourlyPrice)/h")
                                    .font(Theme.smallDetail)
                                    .foregroundStyle(Theme.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                }
            }
        } else {
            SettingsLabeledGroup("macOS computers") {
                HStack(spacing: 12) {
                    Image(systemName: "laptopcomputer")
                        .font(Theme.Glyph.service)
                        .foregroundStyle(Theme.tertiary)
                        .frame(width: 28, height: 28)
                        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    Text(catalog.macAvailabilityMessage ?? "Daytona did not return its macOS catalog.")
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
    }

    // MARK: - Actions

    private func saveKey() {
        do {
            try model.saveDaytonaAPIKey(key)
            key = ""
            problem = nil
            loadCatalog()
        } catch {
            problem = error.localizedDescription
        }
    }

    private func loadCatalog() {
        guard model.hasDaytonaAPIKey else { return }
        loading = true
        problem = nil
        Task {
            defer { loading = false }
            do {
                catalog = try await model.fetchDaytonaCatalog()
                connected = true
            } catch {
                problem = error.localizedDescription
                connected = false
            }
        }
    }

    private func assignmentBinding(for agent: Agent) -> Binding<Bool> {
        Binding(
            get: { model.agent(agent.id)?.daytonaEnabled ?? false },
            set: { enabled in
                guard var changed = model.agent(agent.id) else { return }
                changed.daytonaEnabled = enabled
                model.updateAgent(changed)
            }
        )
    }
}

/// Compact Apple-style status badge for a Daytona cloud computer.
struct ComputerStatusPill: View {
    let status: String
    var platform: DaytonaPlatform? = nil

    private var tint: Color {
        switch status.lowercased() {
        case "running", "started": Theme.tint(.sage)
        case "pending", "starting", "creating": Theme.tint(.amber)
        case "failed", "error": Theme.danger
        default: Theme.tertiary
        }
    }

    private var label: String {
        let state = status.capitalized
        guard let platform else { return state }
        return "\(platform == .macOS ? "macOS" : "Linux") · \(state)"
    }

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(tint)
                .frame(width: 6, height: 6)
            Text(label)
                .font(Theme.tag)
                .foregroundStyle(Theme.secondary)
        }
        .padding(.horizontal, 8)
        .frame(height: 20)
        .background(Theme.canvas, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
    }
}
