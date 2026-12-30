import AppKit
import MusterCore
import SwiftUI

struct BrainSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                ChatGPTPlanSection()
                #if MUSTER_PERSONAL_CLI_BRAINS
                GeminiPlanSection()
                #endif
                LocalBrainsSection()
                SettingsLabeledGroup("API keys", detail: "Keys stay in your Mac's Keychain and only go to the provider they belong to.") {
                    let keyed = model.providers.filter { $0.requiresKey }
                    ForEach(keyed) { provider in
                        if provider.id != keyed.first?.id { SettingsHairline() }
                        ProviderSection(provider: provider)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Coding agents the person already has: found on the Mac, with their version and an update
/// when one is out. A teammate set to one chats through it (ADR 0034).
private struct LocalBrainsSection: View {
    @Environment(AppModel.self) private var model
    @State private var installed: [LocalBrain: String] = [:]
    @State private var latest: [LocalBrain: String] = [:]
    @State private var checked = false
    @State private var updating: LocalBrain?
    @State private var notes: [LocalBrain: String] = [:]
    private let locator = LocalBrainLocator()

    private var brains: [LocalBrain] {
        LocalBrain.enabledCases.filter { $0 != .gemini }
    }

    private var sectionDetail: String {
        #if MUSTER_PERSONAL_CLI_BRAINS
        return "Use your Claude Code, Codex (ChatGPT), or OpenCode sign-in with no API key. Claude Code works in projects with full access; OpenCode follows its active free catalog."
        #else
        return "Use OpenCode already installed on this Mac with no API key. OpenCode follows its active free catalog."
        #endif
    }

    var body: some View {
        SettingsLabeledGroup(
            "On this Mac",
            detail: sectionDetail
        ) {
            ForEach(brains, id: \.self) { brain in
                if brain != brains.first { SettingsHairline() }
                let teammates = model.agents.filter { $0.providerID == brain.providerID }
                HStack(spacing: 12) {
                    BrainMarkTile(brand: brand(for: brain), fallback: brain.name)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(brain.name)
                                .font(Theme.settingTitle)
                                .foregroundStyle(Theme.text)
                            if brain.personalUseOnly {
                                Text("Personal use only")
                                    .font(Theme.tag)
                                    .foregroundStyle(Theme.secondary)
                                    .padding(.horizontal, 6)
                                    .frame(height: 18)
                                    .background(Theme.hairline, in: Capsule())
                            }
                        }
                        HStack(spacing: 6) {
                            if !checked {
                                ProgressView().controlSize(.mini)
                            } else {
                                Circle()
                                    .fill(dotTint(for: brain))
                                    .frame(width: 6, height: 6)
                            }
                            Text(line(for: brain, teammateCount: teammates.count))
                                .lineLimit(2)
                        }
                        .font(Theme.rowDetail)
                        .foregroundStyle(hasUpdate(brain) ? Theme.tint(.amber) : Theme.secondary)
                        .frame(minHeight: 16, alignment: .leading)

                        Text(capabilityNote(for: brain))
                            .font(Theme.smallDetail)
                            .foregroundStyle(Theme.tertiary)
                            .lineLimit(1)

                        if let usage = model.planUsage[brain.providerID] {
                            PlanUsageLine(usage: usage)
                                .padding(.top, 2)
                        }
                    }
                    Spacer(minLength: 8)
                    if !teammates.isEmpty {
                        HStack(spacing: -4) {
                            ForEach(teammates.prefix(4)) { agent in
                                AgentAvatar(agent: agent, size: 18, gaze: .zero)
                            }
                        }
                    }
                    if updating == brain {
                        ProgressView().controlSize(.small)
                    } else if hasUpdate(brain) {
                        Button("Update") { update(brain) }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .task { await check() }
    }

    private func brand(for brain: LocalBrain) -> String {
        switch brain {
        case .claudeCode: "claude"
        case .openCode: "opencode"
        case .codex: "openai"
        case .gemini: "gemini"
        }
    }

    private func dotTint(for brain: LocalBrain) -> Color {
        if hasUpdate(brain) { return Theme.tint(.amber) }
        return installed[brain] != nil ? Theme.tint(.sage) : Theme.tertiary
    }

    private func capabilityNote(for brain: LocalBrain) -> String {
        switch brain {
        case .claudeCode: "Uses your Claude plan · full access in project folders"
        case .openCode: "Follows active free models automatically · or pick any model"
        case .codex: "Local Codex CLI · same ChatGPT plan, runs codex on your Mac with its own tools"
        case .gemini: "Uses your Google AI plan through the Antigravity CLI on this Mac"
        }
    }

    private func hasUpdate(_ brain: LocalBrain) -> Bool {
        guard let have = installed[brain], let newest = latest[brain] else { return false }
        return LocalBrainLocator.isNewer(newest, than: have)
    }

    private func line(for brain: LocalBrain, teammateCount: Int) -> String {
        if let note = notes[brain] { return note }
        guard checked else { return "Looking…" }
        let who = teammateCount == 0 ? "" : teammateCount == 1 ? " · 1 teammate" : " · \(teammateCount) teammates"
        guard let have = installed[brain] else {
            return locator.executable(for: brain) == nil
                ? "Not installed · \(brain.installHint)"
                : "Installed; its version did not answer"
        }
        if hasUpdate(brain), let newest = latest[brain] { return "Update available: \(have) → \(newest)" + who }
        let defaultDisplay = brain.defaultModel.isEmpty ? "plan default" : ModelName.display(brain.defaultModel)
        return "Version \(have) · \(defaultDisplay)" + who
    }

    private func check() async {
        for brain in brains {
            installed[brain] = await locator.version(of: brain)
        }
        checked = true
        for brain in brains where installed[brain] != nil {
            latest[brain] = await LocalBrainLocator.latestVersion(of: brain, fetch: LocalBrainLocator.urlSession)
        }
    }

    private func update(_ brain: LocalBrain) {
        updating = brain
        Task {
            let said = await locator.update(brain)
            installed[brain] = await locator.version(of: brain)
            notes[brain] = hasUpdate(brain) ? said : nil
            updating = nil
        }
    }
}

private struct ChatGPTPlanSection: View {
    @Environment(AppModel.self) private var model
    @State private var problem: String?
    @State private var signingIn: Task<Void, Never>?

    private var teammates: [Agent] {
        model.agents.filter { $0.providerID == ChatGPTPlan.providerID }
    }

    var body: some View {
        SettingsLabeledGroup(
            "ChatGPT plan",
            detail: "Use your ChatGPT plan directly through browser sign-in. Latest follows the models your plan currently lists; choose a specific model to pin it. Tokens stay in Keychain."
        ) {
            HStack(spacing: 12) {
                BrainMarkTile(brand: "openai", fallback: "ChatGPT")
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.isChatGPTSignedIn ? (model.chatGPTLink?.email ?? "ChatGPT account") : "ChatGPT plan")
                        .font(Theme.settingTitle)
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if signingIn != nil {
                            ProgressView().controlSize(.mini)
                        } else {
                            Circle()
                                .fill(statusTint)
                                .frame(width: 6, height: 6)
                        }
                        Text(statusLine)
                            .lineLimit(2)
                    }
                    .font(Theme.rowDetail)
                    .foregroundStyle(problem != nil ? Theme.danger : model.isChatGPTSignedIn ? Theme.tint(.sage) : Theme.secondary)

                    if let usage = model.planUsage[ChatGPTPlan.providerID] {
                        PlanUsageLine(usage: usage)
                            .padding(.top, 2)
                    }
                }
                Spacer(minLength: 8)
                if !teammates.isEmpty {
                    HStack(spacing: -4) {
                        ForEach(teammates.prefix(4)) { agent in
                            AgentAvatar(agent: agent, size: 18, gaze: .zero)
                        }
                    }
                }
                if signingIn != nil {
                    Button("Cancel") {
                        signingIn?.cancel()
                        signingIn = nil
                    }
                    .buttonStyle(SecondaryButtonStyle())
                } else if model.isChatGPTSignedIn {
                    Button("Sign Out") {
                        problem = nil
                        model.signOutOfChatGPT()
                    }
                    .buttonStyle(SecondaryButtonStyle())
                } else {
                    Button("Sign In") { startSignIn() }
                        .buttonStyle(PrimaryButtonStyle())
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            if model.isChatGPTSignedIn, let activeModel = model.chatGPTLink?.model, !activeModel.isEmpty {
                SettingsHairline()
                SettingsValueRow(title: "Default model", value: ModelName.display(activeModel))
            }
        }
        .onDisappear { signingIn?.cancel() }
    }

    private var statusTint: Color {
        if problem != nil { return Theme.danger }
        return model.isChatGPTSignedIn ? Theme.tint(.sage) : Theme.tertiary
    }

    private var statusLine: String {
        if signingIn != nil { return "Waiting for you in the browser…" }
        if let problem { return problem }
        let users = teammates.count
        let who = users == 0 ? "" : users == 1 ? " · 1 teammate" : " · \(users) teammates"
        guard model.isChatGPTSignedIn else { return "Not signed in" + who }
        let tier = model.chatGPTLink?.planTier.map { " · \($0.title)" } ?? ""
        let count = model.chatGPTLink?.availableModels?.count ?? 0
        let modelsPart = count > 0 ? " · \(count) \(count == 1 ? "model" : "models")" : ""
        return "Connected" + tier + modelsPart + who
    }

    private func startSignIn() {
        problem = nil
        signingIn = Task {
            let failure = await model.signInToChatGPT(open: { NSWorkspace.shared.open($0) })
            signingIn = nil
            problem = failure
            if failure == nil { NSApp.activate() }
        }
    }
}

/// The person's Google AI plan, through Google's own Antigravity CLI sign-in. The CLI owns the
/// session; Muster only reads who is connected and asks it to open the browser login.
private struct GeminiPlanSection: View {
    @Environment(AppModel.self) private var model
    @State private var status: GeminiLoginStatus?
    @State private var problem: String?
    @State private var signingIn = false

    private let providerID = LocalBrain.gemini.providerID

    private var teammates: [Agent] {
        model.agents.filter { $0.providerID == providerID }
    }

    var body: some View {
        SettingsLabeledGroup(
            "Gemini plan",
            detail: "Use your Google AI plan through the Antigravity CLI's Google sign-in. The CLI keeps the session; Muster stores no tokens. It works with Muster's tools and your connectors, asking first as always; with full access in a project it uses its own."
        ) {
            HStack(spacing: 12) {
                BrainMarkTile(brand: "gemini", fallback: "Gemini")
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(Theme.settingTitle)
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if signingIn || status == nil {
                            ProgressView().controlSize(.mini)
                        } else {
                            Circle()
                                .fill(statusTint)
                                .frame(width: 6, height: 6)
                        }
                        Text(statusLine)
                            .lineLimit(2)
                    }
                    .font(Theme.rowDetail)
                    .foregroundStyle(problem != nil ? Theme.danger : tint)
                }
                Spacer(minLength: 8)
                if !teammates.isEmpty {
                    HStack(spacing: -4) {
                        ForEach(teammates.prefix(4)) { agent in
                            AgentAvatar(agent: agent, size: 18, gaze: .zero)
                        }
                    }
                }
                if signingIn {
                    ProgressView().controlSize(.small)
                } else if let status, status.installed, !status.signedIn {
                    Button("Sign In") { startSignIn() }
                        .buttonStyle(PrimaryButtonStyle())
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .task { await refresh() }
    }

    private var title: String {
        if let status, status.signedIn, let email = status.email { return email }
        return "Gemini plan"
    }

    private var tint: Color {
        if problem != nil { return Theme.danger }
        return status?.signedIn == true ? Theme.tint(.sage) : Theme.secondary
    }

    private var statusTint: Color {
        if problem != nil { return Theme.danger }
        return status?.signedIn == true ? Theme.tint(.sage) : Theme.tertiary
    }

    private var statusLine: String {
        if signingIn { return "Waiting for Google in your browser…" }
        if let problem { return problem }
        guard let status else { return "Checking…" }
        let users = teammates.count
        let who = users == 0 ? "" : users == 1 ? " · 1 teammate" : " · \(users) teammates"
        guard status.installed else {
            return "Not installed · \(LocalBrain.gemini.installHint)"
        }
        guard status.signedIn else { return "Not signed in" + who }
        let count = model.offeredModels[providerID]?.count ?? 0
        let models = count > 0 ? " · \(count) \(count == 1 ? "model" : "models")" : ""
        return "Connected" + models + who
    }

    private func refresh() async {
        let next = await model.geminiLoginStatus()
        status = next
        if next.signedIn {
            await model.loadModels(for: providerID)
        }
    }

    private func startSignIn() {
        problem = nil
        signingIn = true
        Task {
            let failure = await model.signInToGeminiPlan()
            signingIn = false
            problem = failure
            await refresh()
            if failure == nil { NSApp.activate() }
        }
    }
}

/// Shared 32 pt provider mark tile so ChatGPT plan, local CLIs, and API keys line up identically.
private struct BrainMarkTile: View {
    let brand: String?
    let fallback: String

    var body: some View {
        Group {
            if let brand, let mark = BrandImages.menuImage(for: brand, side: 18) {
                Image(nsImage: mark).renderingMode(mark.isTemplate ? .template : .original)
            } else {
                Text(fallback.prefix(1).uppercased())
                    .font(Theme.monogram)
            }
        }
        .foregroundStyle(Theme.text)
        .frame(width: 32, height: 32)
        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

/// One provider in the API keys list: a line with its state, opened to paste or change the key.
/// A pasted key is saved and checked at once; nothing else needs a click.
private struct ProviderSection: View {
    @Environment(AppModel.self) private var model
    let provider: ProviderConfig
    @State private var key = ""
    @State private var defaultModel = ""
    @State private var baseURL = ""
    @State private var status: Status = .unknown
    @State private var open = false
    @State private var showsAdvanced = false
    @State private var hovering = false

    enum Status: Equatable {
        case unknown, checking, connected, failed(String)
    }

    private var teammates: [Agent] {
        model.agents.filter { $0.providerID == provider.id }
    }

    private var hasKey: Bool { !model.apiKey(for: provider.id).isEmpty }

    private var line: (text: String, tint: Color) {
        let users = teammates.count
        let who = users == 0 ? "" : users == 1 ? " · 1 teammate" : " · \(users) teammates"
        switch status {
        case .checking: return ("Checking…", Theme.secondary)
        case .connected: return ("Connected" + who, Theme.tint(.sage))
        case let .failed(problem): return (problem, Theme.danger)
        case .unknown: return hasKey ? ("Key saved" + who, Theme.secondary) : (users > 0 ? "No key yet · \(users) waiting" : "No key yet", users > 0 ? Theme.tint(.amber) : Theme.tertiary)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(Theme.settle) { open.toggle() } } label: {
                HStack(spacing: 12) {
                    BrainMarkTile(brand: provider.brand, fallback: provider.name)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(provider.name)
                            .font(Theme.settingTitle)
                            .foregroundStyle(Theme.text)
                        HStack(spacing: 6) {
                            if status == .checking {
                                ProgressView().controlSize(.mini)
                            } else {
                                Circle().fill(line.tint).frame(width: 6, height: 6)
                            }
                            Text(line.text).lineLimit(1).truncationMode(.tail)
                        }
                        .font(Theme.rowDetail)
                        .foregroundStyle(status == .connected || status == .unknown && !hasKey && !teammates.isEmpty ? line.tint : Theme.secondary)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: -4) {
                        ForEach(teammates.prefix(4)) { agent in
                            AgentAvatar(agent: agent, size: 18, gaze: .zero)
                        }
                    }
                    Text(open ? "Done" : hasKey ? "Edit" : "Add key")
                        .font(Theme.control)
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(hovering ? Theme.selected : Theme.hover, in: Capsule())
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.quiet)
            .clickable()
            .onHover { hovering = $0 }

            if open {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        SecureField("Paste your \(provider.name) key", text: $key)
                            .textFieldStyle(.plain)
                            .font(Theme.body)
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .onSubmit(saveAndCheck)
                        Button("Save", action: saveAndCheck)
                            .buttonStyle(PrimaryButtonStyle())
                            .disabled(key.isEmpty || status == .checking)
                    }
                    HStack(spacing: 14) {
                        if let url = provider.keysURL {
                            Link(destination: url) {
                                Label("Get a key", systemImage: "arrow.up.forward.square")
                            }
                        }
                        if hasKey {
                            Button("Remove Key…", role: .destructive) {
                                Removal.key(for: provider.name) {
                                    key = ""
                                    try? model.setAPIKey("", for: provider.id)
                                    status = .unknown
                                }.ask()
                            }
                            .buttonStyle(.quiet)
                        }
                        Spacer()
                        Button(showsAdvanced ? "Fewer options" : "Model and address") { withAnimation(Theme.settle) { showsAdvanced.toggle() } }
                            .buttonStyle(.quiet)
                    }
                    .font(Theme.control)
                    .foregroundStyle(Theme.secondary)
                    .clickable()
                    if showsAdvanced {
                        VStack(spacing: 0) {
                            SettingsFieldRow(title: "Default model") {
                                TextField(provider.defaultModel, text: $defaultModel).onSubmit(saveDetails)
                            }
                            SettingsHairline()
                            SettingsFieldRow(title: "Base URL") {
                                TextField("Base URL", text: $baseURL).onSubmit(saveDetails)
                            }
                        }
                        .background(Theme.canvas.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.leading, 44)
                .padding(.bottom, 14)
                .transition(.opacity)
            }
        }
        .onAppear {
            key = model.apiKey(for: provider.id)
            defaultModel = provider.defaultModel
            baseURL = provider.baseURL.absoluteString
        }
        .onChange(of: key) { _, typed in
            // A whole key pasted at once is saved and checked right away.
            if typed.count >= 20, model.apiKey(for: provider.id).isEmpty { saveAndCheck() }
        }
        .onDisappear {
            saveKey()
            saveDetails()
        }
    }

    private func saveAndCheck() {
        saveKey()
        saveDetails()
        guard !key.isEmpty else { return }
        Task { await check() }
    }

    private func saveKey() {
        guard key != model.apiKey(for: provider.id) else { return }
        do {
            try model.setAPIKey(key, for: provider.id)
            status = .unknown
        } catch {
            status = .failed("Could not save the key: \(error.localizedDescription)")
        }
    }

    private func saveDetails() {
        var updated = provider
        if let url = URL(string: baseURL), url.scheme != nil { updated.baseURL = url }
        if !defaultModel.trimmingCharacters(in: .whitespaces).isEmpty { updated.defaultModel = defaultModel }
        if updated != provider { model.updateProvider(updated) }
    }

    private func check() async {
        status = .checking
        if let problem = await model.checkConnection(provider.id) {
            status = .failed(problem)
        } else {
            status = .connected
        }
        if status == .connected { withAnimation(Theme.settle) { open = false } }
    }
}

/// How much of a plan's window the last answer left used: a thin bar and when it resets.
struct PlanUsageLine: View {
    let usage: PlanUsage

    var body: some View {
        HStack(spacing: 8) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.hairlineStrong)
                    Capsule()
                        .fill(usage.used > 0.85 ? Theme.tint(.amber) : Theme.tint(.sage))
                        .frame(width: proxy.size.width * min(1, max(0, usage.used)))
                }
            }
            .frame(width: 90, height: 4)
            Text("\(Int((usage.used * 100).rounded()))% of the 5-hour window"
                 + (usage.resetsAt.map { " · resets \($0.formatted(date: .omitted, time: .shortened))" } ?? "")
                 + (usage.weekly.map { " · \(Int(($0 * 100).rounded()))% this week" } ?? ""))
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.secondary)
                .monospacedDigit()
        }
        .help("As of the last answer through it, \(usage.seenAt.formatted(date: .omitted, time: .shortened))")
    }
}
