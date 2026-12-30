import AppKit
import MusterCore
import SwiftUI

/// Unified, dead-centered two-column Studio Card for first-launch onboarding: live eye-tracking
/// preview stage on the left, focused setup controls + integrated footer on the right. Scales
/// gracefully from 1180×760 up to fullscreen 4K monitors without misaligned blocks or dead voids.
public struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public enum Step: Int, CaseIterable {
        case teammate = 0
        case brain = 1
        case connector = 2

        var title: String {
            switch self {
            case .teammate: "Teammate"
            case .brain: "Brain"
            case .connector: "Tools"
            }
        }
    }

    private let stableAvatarID = UUID(uuidString: "0B0A1D00-0000-4000-8000-000000000001")!
    private let connectorIDs = ["github", "notion", "linear", "vercel", "firecrawl", "playwright"]
    private let featuredEyes: [EyeStyle] = [.classic, .cheerful, .curious, .wink, .focused, .sleepy]
    let onDismiss: (() -> Void)?

    @State private var step: Step
    @State private var name: String = ""
    @State private var role: String = ""
    @State private var instructions: String = ""
    @State private var look: Look = .bloom
    @State private var eyeStyle: EyeStyle = .classic
    @State private var avatarFinish: AvatarFinish = .flat
    @State private var tint: Tint = .sage
    @State private var showingAvatarCustomizer = false
    @State private var heroPulse = 0
    @State private var shuffleAngle: Double = 0
    @State private var selectedProviderID: UUID?
    @State private var apiKeyDraft: String = ""
    @State private var signingInChatGPT = false
    @State private var signInError: String?
    @State private var selectedConnectorIDs: Set<String> = []
    @State private var enableDaytona = false
    @State private var installedBrains: Set<LocalBrain> = []
    @State private var initialized = false

    @Namespace private var stepIndicatorNamespace
    @Namespace private var finishSwitchNamespace

    private var trimmedName: String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "Lead" : clean
    }

    private var selectedProvider: ProviderConfig? {
        guard let id = selectedProviderID else { return model.providers.first }
        return model.provider(id)
    }

    private var selectedProviderReady: Bool {
        guard let provider = selectedProvider else { return false }
        if provider.id == ChatGPTPlan.providerID { return model.isChatGPTSignedIn }
        if let local = LocalBrain(providerID: provider.id) { return installedBrains.contains(local) }
        return !model.apiKey(for: provider.id).isEmpty || !apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var selectedConnectorTemplates: [ConnectorTemplate] {
        connectorIDs.compactMap { id in
            selectedConnectorIDs.contains(id) ? ConnectorCatalog.template(id: id) : nil
        }
    }

    private var previewAgent: Agent {
        Agent(
            id: stableAvatarID,
            name: trimmedName,
            role: role.trimmingCharacters(in: .whitespacesAndNewlines),
            providerID: selectedProviderID ?? model.providers.first?.id ?? ChatGPTPlan.providerID,
            model: selectedProvider.map { model.preferredModel(for: $0.id) } ?? "",
            tint: tint,
            look: look,
            eyeStyle: eyeStyle,
            avatarFinish: avatarFinish
        )
    }

    private var customizerBinding: Binding<Agent> {
        Binding(
            get: { previewAgent },
            set: { updated in
                look = updated.look
                eyeStyle = updated.resolvedEyeStyle
                avatarFinish = updated.resolvedFinish
                tint = updated.tint
                triggerHeroPulse()
            }
        )
    }

    public init(initialStep: Step = .teammate, onDismiss: (() -> Void)? = nil) {
        self.onDismiss = onDismiss
        _step = State(initialValue: initialStep)
    }

    public var body: some View {
        ZStack {
            // Black and white all around, so the only color is the teammate being made.
            Theme.canvas.ignoresSafeArea()
            DotField(light: backdrop, ink: Theme.text.opacity(0.5))
                .ignoresSafeArea()

            VStack(spacing: 0) {
                OnboardingTopBar(
                    step: step,
                    namespace: stepIndicatorNamespace,
                    dismissLabel: onDismiss == nil ? "Skip" : "Close",
                    onSelectStep: moveToStep,
                    onDismiss: dismissOnboarding
                )

                Spacer(minLength: 10)

                // Unified dead-centered Studio Card: both panes share exact top, bottom, and center.
                HStack(spacing: 0) {
                    OnboardingPreviewStage(
                        step: step,
                        agent: previewAgent,
                        provider: selectedProvider,
                        providerReady: selectedProviderReady,
                        selectedConnectors: selectedConnectorTemplates,
                        enableDaytona: enableDaytona,
                        heroPulse: heroPulse,
                        shuffleAngle: shuffleAngle,
                        showingCustomizer: $showingAvatarCustomizer,
                        customizerBinding: customizerBinding
                    )
                    .frame(width: 396)

                    Rectangle()
                        .fill(Theme.hairline)
                        .frame(width: 1)

                    VStack(spacing: 0) {
                        // Content sits cleanly centered vertically inside the right pane.
                        // Taller than the pane, it scrolls: it never pushes the buttons to the edge.
                        GeometryReader { pane in
                            ScrollView {
                                stepContent
                                    .id(step)
                                    .transition(stepTransition)
                                    .padding(.horizontal, 28)
                                    .padding(.vertical, 24)
                                    .frame(maxWidth: .infinity, minHeight: pane.size.height, alignment: .leading)
                            }
                            .scrollBounceBehavior(.basedOnSize)
                        }

                        Rectangle()
                            .fill(Theme.hairline)
                            .frame(height: 1)

                        OnboardingFooterBar(
                            step: step,
                            teammateName: trimmedName,
                            onBack: stepBack,
                            onNext: stepForward,
                            onFinish: finishSetup
                        )
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.canvas.opacity(0.7))
                }
                .frame(maxWidth: 1020)
                .frame(maxHeight: Theme.Onboarding.cardHeight)
                .layoutPriority(1)
                .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(Theme.hairlineStrong, lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.18), radius: 28, y: 14)
                .padding(.horizontal, 32)

                Spacer(minLength: 18)
            }
        }
        // Live Core Animation eye-tracking runs only on the single hero avatar; thumbnails stay still.
        .gazeBlock()
        .environment(\.avatarsStill, false)
        .animation(reduceMotion ? .easeOut(duration: 0.14) : Theme.settle, value: step)
        .onAppear(perform: seedFromFirstAgent)
        .task { detectLocalBrains() }
    }

    /// The light crosses the window as the steps go by.
    private var backdrop: DotLight {
        switch step {
        case .teammate: DotLight(x: 1, y: 0, reach: 1.25, strength: 0.75)
        case .brain: DotLight(x: 1, y: 1, reach: 1.25, strength: 0.75)
        case .connector: DotLight(x: 0, y: 1, reach: 0.95, strength: 0.75)
        }
    }

    private var stepTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .opacity.combined(with: .offset(x: 14)),
                removal: .opacity.combined(with: .offset(x: -10))
            )
    }

    @ViewBuilder
    private var stepContent: some View {
        switch step {
        case .teammate:
            teammateStep
        case .brain:
            brainStep
        case .connector:
            connectorStep
        }
    }

    private var teammateStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Meet your first teammate")
                    .font(Theme.onboardingHero)
                    .tracking(-0.5)
                    .foregroundStyle(Theme.text)
                Text("Give them a shape, expressive eyes, and a clear focus. You can add a whole crew later.")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
            }

            VStack(spacing: 0) {
                // Character row (2x6 static grid so only the big hero avatar runs Core Animation)
                HStack(alignment: .top) {
                    Text("Character")
                        .font(Theme.control)
                        .foregroundStyle(Theme.secondary)
                        .padding(.top, 8)
                    Spacer()
                    let columns = Array(repeating: GridItem(.fixed(34), spacing: 5), count: 6)
                    LazyVGrid(columns: columns, spacing: 5) {
                        ForEach(Look.allCases, id: \.self) { option in
                            let chosen = look == option
                            Button {
                                look = option
                                triggerHeroPulse()
                            } label: {
                                AgentAvatar(
                                    agent: Agent(
                                        id: stableAvatarID, name: "", providerID: stableAvatarID, model: "",
                                        tint: tint, look: option, eyeStyle: eyeStyle, avatarFinish: avatarFinish
                                    ),
                                    size: 25,
                                    gaze: .zero
                                )
                                .padding(4)
                                .background(
                                    Theme.selected.shown(when: chosen),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(Theme.tint(tint).opacity(0.65).shown(when: chosen), lineWidth: 1.2)
                                )
                            }
                            .buttonStyle(PressableStyle())
                            .clickable()
                            .help(option.rawValue.capitalized)
                            .accessibilityLabel(option.rawValue.capitalized)
                        }
                    }
                    .environment(\.avatarsStill, true)
                    .fixedSize()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)

                SettingsHairline()

                // Inline Eyes quick strip + Plush/Flat sliding switch + Shuffle
                HStack(spacing: 8) {
                    Text("Style & Eyes")
                        .font(Theme.control)
                        .foregroundStyle(Theme.secondary)
                    Spacer(minLength: 6)
                    HStack(spacing: 3) {
                        ForEach(featuredEyes, id: \.self) { option in
                            let chosen = eyeStyle == option
                            Button {
                                eyeStyle = option
                                triggerHeroPulse()
                            } label: {
                                AgentAvatar(
                                    agent: Agent(
                                        id: stableAvatarID, name: "", providerID: stableAvatarID, model: "",
                                        tint: tint, look: look, eyeStyle: option, avatarFinish: avatarFinish
                                    ),
                                    size: 20,
                                    gaze: .zero
                                )
                                .padding(3)
                                .background(Theme.selected.shown(when: chosen), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(Theme.tint(tint).opacity(0.6).shown(when: chosen), lineWidth: 1)
                                )
                            }
                            .buttonStyle(PressableStyle())
                            .clickable()
                            .help(option.title)
                        }
                    }
                    .environment(\.avatarsStill, true)

                    Button {
                        showingAvatarCustomizer.toggle()
                    } label: {
                        Text("All 12…")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.secondary)
                            .padding(.horizontal, 7)
                            .frame(height: 24)
                            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
                    }
                    .buttonStyle(PressableStyle())
                    .clickable()
                    .help("Open all 12 eye styles, shapes, and import")

                    HStack(spacing: 2) {
                        ForEach(AvatarFinish.allCases, id: \.self) { option in
                            Button {
                                withAnimation(reduceMotion ? nil : Theme.settle) {
                                    avatarFinish = option
                                }
                                triggerHeroPulse()
                            } label: {
                                Text(option.title)
                                    .font(Theme.caption)
                                    .foregroundStyle(avatarFinish == option ? Theme.text : Theme.secondary)
                                    .padding(.horizontal, 8)
                                    .frame(height: 20)
                                    .background {
                                        if avatarFinish == option {
                                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                .fill(Theme.selected)
                                                .matchedGeometryEffect(id: "onboardingFinish", in: finishSwitchNamespace)
                                        }
                                    }
                            }
                            .buttonStyle(PressableStyle())
                            .clickable()
                        }
                    }
                    .padding(2)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))

                    Button(action: shuffleAvatar) {
                        Image(systemName: "shuffle")
                            .font(Theme.Glyph.smallButton)
                            .foregroundStyle(Theme.secondary)
                            .frame(width: 24, height: 24)
                            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
                    }
                    .buttonStyle(PressableStyle())
                    .clickable()
                    .help("Shuffle shape, eyes, and color")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                SettingsHairline()

                // Color row (2x6 grid for all 12 curated tints)
                HStack(alignment: .top) {
                    Text("Color")
                        .font(Theme.control)
                        .foregroundStyle(Theme.secondary)
                        .padding(.top, 4)
                    Spacer()
                    let tintColumns = Array(repeating: GridItem(.fixed(24), spacing: 9), count: 6)
                    LazyVGrid(columns: tintColumns, spacing: 6) {
                        ForEach(Tint.paletteOrder, id: \.self) { swatch in
                            let chosen = tint == swatch
                            Button {
                                tint = swatch
                                triggerHeroPulse()
                            } label: {
                                Circle()
                                    .fill(Theme.avatarColor(swatch, finish: avatarFinish))
                                    .frame(width: 17, height: 17)
                                    .padding(3)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(Theme.text.opacity(0.6).shown(when: chosen), lineWidth: 1.5)
                                    )
                            }
                            .buttonStyle(PressableStyle())
                            .clickable()
                            .help(swatch.displayName)
                            .accessibilityLabel(swatch.displayName)
                        }
                    }
                    .fixedSize()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)

                SettingsHairline()

                // Name and Role side-by-side for balanced horizontal density
                HStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Text("Name")
                            .font(Theme.control)
                            .foregroundStyle(Theme.secondary)
                        TextField("Lead", text: $name)
                            .textFieldStyle(.plain)
                            .font(Theme.body)
                            .foregroundStyle(Theme.text)
                            .multilineTextAlignment(.trailing)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)

                    Rectangle()
                        .fill(Theme.hairline)
                        .frame(width: 1, height: 22)

                    HStack(spacing: 8) {
                        Text("Role")
                            .font(Theme.control)
                            .foregroundStyle(Theme.secondary)
                        TextField("Runs the crew", text: $role)
                            .textFieldStyle(.plain)
                            .font(Theme.body)
                            .foregroundStyle(Theme.text)
                            .multilineTextAlignment(.trailing)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                }
            }
            .settingsCard()

            // Full-width 4-column role preset bar (perfectly aligned to the card edges)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(Self.rolePresets, id: \.title) { preset in
                    OnboardingPresetChip(
                        title: preset.title,
                        symbol: preset.symbol,
                        active: role == preset.role
                    ) {
                        applyPreset(preset)
                    }
                }
            }
        }
    }

    private var brainStep: some View {
        let localOptions = model.providers.filter { $0.id == ChatGPTPlan.providerID || LocalBrain(providerID: $0.id) != nil }
        let apiOrder = ["Anthropic", "OpenAI", "Gemini", "DeepSeek", "xAI"]
        let apiOptions = apiOrder.compactMap { name in model.providers.first { $0.name == name } }

        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Pick a brain for \(trimmedName)")
                    .font(Theme.onboardingTitle)
                    .tracking(-0.4)
                    .foregroundStyle(Theme.text)
                Text("Use your ChatGPT, Claude Code or Gemini plan, local CLIs, or paste an API key. Switch anytime.")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
            }

            VStack(spacing: 9) {
                VStack(spacing: 0) {
                    ForEach(Array(localOptions.enumerated()), id: \.element.id) { index, config in
                        if index > 0 { SettingsHairline() }
                        brainRow(config)
                    }
                }
                .settingsCard()

                VStack(spacing: 0) {
                    ForEach(Array(apiOptions.enumerated()), id: \.element.id) { index, config in
                        if index > 0 { SettingsHairline() }
                        brainRow(config)
                    }
                    if let selected = selectedProvider, selected.requiresKey {
                        SettingsHairline()
                        HStack(spacing: 10) {
                            Image(systemName: "key")
                                .font(Theme.Glyph.panelRow)
                                .foregroundStyle(Theme.secondary)
                            SecureField("Paste \(selected.name) API key (optional)", text: $apiKeyDraft)
                                .textFieldStyle(.plain)
                                .font(Theme.body)
                                .foregroundStyle(Theme.text)
                            if let keysURL = selected.keysURL {
                                Button("Get Key") { NSWorkspace.shared.open(keysURL) }
                                    .buttonStyle(.textLink)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                    }
                }
                .settingsCard()

                if let signInError {
                    Text(signInError)
                        .font(Theme.smallDetail)
                        .foregroundStyle(Theme.danger)
                }
            }
        }
    }

    private var connectorStep: some View {
        let templates = connectorIDs.compactMap { ConnectorCatalog.template(id: $0) }
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Equip \(trimmedName) with tools")
                    .font(Theme.onboardingTitle)
                    .tracking(-0.4)
                    .foregroundStyle(Theme.text)
                Text("Connect apps over MCP or spin up a cloud computer. Every external action asks your OK first.")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(templates) { template in
                    OnboardingConnectorTile(
                        template: template,
                        selected: selectedConnectorIDs.contains(template.id),
                        accentTint: Theme.tint(tint)
                    ) {
                        toggleConnector(template.id)
                    }
                }
            }

            HStack(spacing: 12) {
                Image(systemName: "cloud.fill")
                    .font(Theme.Glyph.service)
                    .foregroundStyle(enableDaytona ? Theme.tint(.sky) : Theme.secondary)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Daytona cloud computer")
                        .font(Theme.bodyEmphasis)
                        .foregroundStyle(Theme.text)
                    Text("Let \(trimmedName) spin up its own isolated Linux or Mac cloud sandbox")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.tertiary)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: $enableDaytona)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                enableDaytona ? Theme.tint(.sky).opacity(0.08) : Theme.raised,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(enableDaytona ? Theme.tint(.sky).opacity(0.45) : Theme.hairline, lineWidth: 1)
            )
            .animation(Theme.quick, value: enableDaytona)

            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(Theme.Glyph.smallButton)
                    .foregroundStyle(Theme.tertiary)
                Text("You can browse 25+ more connectors, skills, and ready-made teammates anytime in the Library.")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
            }
        }
    }
}

// MARK: - Actions & Helpers

private extension OnboardingView {
    struct RolePreset {
        let title: String
        let symbol: String
        let role: String
        let instructions: String
    }

    static let rolePresets: [RolePreset] = [
        RolePreset(
            title: "Coding Lead",
            symbol: "chevron.left.forwardslash.chevron.right",
            role: "Architecture & code",
            instructions: "Think like a staff engineer. Read files before editing, keep diffs tight, and verify with tests."
        ),
        RolePreset(
            title: "PR Reviewer",
            symbol: "arrow.triangle.pull",
            role: "Code & PR review",
            instructions: "Review diffs critically for correctness, edge cases, security, and clarity. Cite exact files and line numbers."
        ),
        RolePreset(
            title: "Researcher",
            symbol: "magnifyingglass",
            role: "Deep research",
            instructions: "Synthesize sources clearly, distinguish facts from guesses, and lead with the answer."
        ),
        RolePreset(
            title: "Operations",
            symbol: "tray.full",
            role: "Inbox, docs & tasks",
            instructions: "Keep messages crisp, track loose ends, and ask before sending anything externally."
        ),
    ]

    func triggerHeroPulse() {
        heroPulse += 1
    }

    func shuffleAvatar() {
        look = Look.allCases.randomElement() ?? look
        eyeStyle = EyeStyle.allCases.randomElement() ?? .classic
        tint = Tint.allCases.randomElement() ?? tint
        triggerHeroPulse()
        guard !reduceMotion else { return }
        withAnimation(Theme.quick) {
            shuffleAngle = shuffleAngle >= 0 ? -7 : 7
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            withAnimation(Theme.settle) {
                shuffleAngle = 0
            }
        }
    }

    func applyPreset(_ preset: RolePreset) {
        if name.trimmingCharacters(in: .whitespaces).isEmpty || name == "Lead" {
            name = preset.title == "Coding Lead" ? "Lead" : preset.title
        }
        role = preset.role
        instructions = preset.instructions
        triggerHeroPulse()
    }

    func toggleConnector(_ id: String) {
        withAnimation(reduceMotion ? nil : Theme.quick) {
            if selectedConnectorIDs.contains(id) {
                selectedConnectorIDs.remove(id)
            } else {
                selectedConnectorIDs.insert(id)
            }
        }
        triggerHeroPulse()
    }

    func moveToStep(_ target: Step) {
        if step == .brain { commitBrainKeyIfEntered() }
        withAnimation(reduceMotion ? .easeOut(duration: 0.14) : Theme.settle) {
            step = target
        }
    }

    func stepBack() {
        guard let previous = Step(rawValue: step.rawValue - 1) else { return }
        moveToStep(previous)
    }

    func stepForward() {
        guard let next = Step(rawValue: step.rawValue + 1) else { return }
        moveToStep(next)
    }

    func dismissOnboarding() {
        if let onDismiss {
            onDismiss()
        } else {
            model.completeOnboarding()
        }
    }

    func brainRow(_ config: ProviderConfig) -> some View {
        let chosen = selectedProviderID == config.id
        let localBrain = LocalBrain(providerID: config.id)
        let status: (text: String, ready: Bool) = {
            if config.id == ChatGPTPlan.providerID {
                return model.isChatGPTSignedIn ? ("Connected", true) : ("Sign in", false)
            }
            if let localBrain {
                return installedBrains.contains(localBrain) ? ("Installed", true) : ("CLI", false)
            }
            return !model.apiKey(for: config.id).isEmpty ? ("Key saved", true) : ("API key", false)
        }()

        return OnboardingBrainRow(
            name: config.name,
            subtitle: brainSubtitle(for: config),
            brand: config.brand,
            chosen: chosen,
            accentTint: Theme.tint(tint),
            statusText: status.text,
            statusReady: status.ready,
            showsSignIn: config.id == ChatGPTPlan.providerID && !model.isChatGPTSignedIn,
            signingIn: signingInChatGPT,
            onSelect: {
                selectedProviderID = config.id
                apiKeyDraft = ""
                signInError = nil
                triggerHeroPulse()
            },
            onSignIn: {
                selectedProviderID = config.id
                signingInChatGPT = true
                signInError = nil
                Task {
                    let problem = await model.signInToChatGPT(open: { NSWorkspace.shared.open($0) })
                    signingInChatGPT = false
                    signInError = problem
                }
            }
        )
    }

    func brainSubtitle(for config: ProviderConfig) -> String {
        if config.id == ChatGPTPlan.providerID {
            return "Direct API · Muster tools & approvals on your ChatGPT plan"
        }
        switch LocalBrain(providerID: config.id) {
        case .claudeCode: return "Claude plan · native project tools"
        case .codex: return "Local Codex CLI · same ChatGPT plan, Codex’s own tools"
        case .openCode: return "Free active coding models · zero key needed"
        case .gemini: return "Google AI plan · Antigravity CLI on this Mac"
        case nil: return ModelName.display(config.defaultModel)
        }
    }

    func seedFromFirstAgent() {
        guard !initialized else { return }
        initialized = true
        if let first = model.agents.first {
            name = first.name
            role = first.role
            instructions = first.instructions
            look = first.look
            eyeStyle = first.resolvedEyeStyle
            avatarFinish = first.resolvedFinish
            tint = first.tint
            selectedProviderID = first.providerID
            enableDaytona = first.daytonaEnabled
        } else {
            selectedProviderID = model.providers.first?.id
        }
    }

    func detectLocalBrains() {
        Task.detached(priority: .utility) {
            let locator = LocalBrainLocator()
            let found = Set(LocalBrain.enabledCases.filter { locator.executable(for: $0) != nil })
            await MainActor.run {
                installedBrains = found
            }
        }
    }

    func commitBrainKeyIfEntered() {
        guard let provider = selectedProvider, provider.requiresKey else { return }
        let key = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        try? model.setAPIKey(key, for: provider.id)
        apiKeyDraft = ""
    }

    func finishSetup() {
        commitBrainKeyIfEntered()
        var target = model.agents.first ?? model.addAgent()
        target.name = trimmedName
        target.role = role.trimmingCharacters(in: .whitespacesAndNewlines)
        if !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            target.instructions = instructions
        }
        target.look = look
        target.eyeStyle = eyeStyle
        target.avatarFinish = avatarFinish
        target.tint = tint
        if let provider = selectedProvider {
            target.providerID = provider.id
            target.model = model.preferredModel(for: provider.id)
        }
        target.daytonaEnabled = enableDaytona

        for templateID in selectedConnectorIDs.sorted() {
            guard let template = ConnectorCatalog.template(id: templateID) else { continue }
            let existing = model.connectors.first { $0.name.caseInsensitiveCompare(template.name) == .orderedSame }
            let connector = existing ?? model.addConnector(template.makeConnector())
            if !target.connectors.contains(where: { $0.connectorID == connector.id }) {
                target.connectors.append(AgentConnector(connectorID: connector.id, allowsReadOnly: true))
            }
        }

        model.updateAgent(target)
        model.selectedAgentID = target.id
        model.completeOnboarding()
        onDismiss?()
    }
}

// MARK: - Chrome & Control Subviews

/// Top navigation band with clickable, sliding step pills and Skip/Close button.
private struct OnboardingTopBar: View {
    let step: OnboardingView.Step
    let namespace: Namespace.ID
    let dismissLabel: String
    let onSelectStep: (OnboardingView.Step) -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack {
            Spacer()
            HStack(spacing: 4) {
                ForEach(OnboardingView.Step.allCases, id: \.self) { item in
                    OnboardingStepPill(
                        number: item.rawValue + 1,
                        title: item.title,
                        active: item == step,
                        completed: item.rawValue < step.rawValue,
                        namespace: namespace
                    ) {
                        onSelectStep(item)
                    }
                }
            }
            .padding(3)
            .background(Theme.raised, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
            Spacer()
        }
        .overlay(alignment: .trailing) {
            Button(dismissLabel, action: onDismiss)
                .buttonStyle(.textLink)
                // Its own ground, as the steps have: the dots run right behind it.
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(Theme.raised, in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
                .padding(.trailing, 20)
        }
        .frame(height: 54)
        .background(WindowDragArea())
    }
}

private struct OnboardingStepPill: View {
    let number: Int
    let title: String
    let active: Bool
    let completed: Bool
    let namespace: Namespace.ID
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if completed {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.tint(.sage))
                } else {
                    Text("\(number)")
                        .font(Theme.count)
                        .foregroundStyle(active ? Theme.text : Theme.tertiary)
                }
                Text(title)
                    .font(Theme.smallButton)
                    .foregroundStyle(active || hovering ? Theme.text : Theme.secondary)
            }
            .padding(.horizontal, 11)
            .frame(height: 24)
            .background {
                if active {
                    Capsule()
                        .fill(Theme.selected)
                        .matchedGeometryEffect(id: "onboardingStepPill", in: namespace)
                } else if hovering {
                    Capsule().fill(Theme.hover)
                }
            }
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
    }
}

/// Integrated footer bar inside the bottom of the right pane so primary actions stay close to the form.
private struct OnboardingFooterBar: View {
    let step: OnboardingView.Step
    let teammateName: String
    let onBack: () -> Void
    let onNext: () -> Void
    let onFinish: () -> Void

    var body: some View {
        HStack {
            if step.rawValue > 0 {
                Button("Back", action: onBack)
                    .buttonStyle(SecondaryButtonStyle())
            } else {
                Text("Step 1 of 3 · You can edit everything later")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.tertiary)
            }
            Spacer()
            if step.rawValue < OnboardingView.Step.allCases.count - 1 {
                Button(action: onNext) {
                    HStack(spacing: 5) {
                        Text("Continue")
                        Image(systemName: "arrow.right")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
            } else {
                Button("Start with \(teammateName)", action: onFinish)
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 28)
        .frame(height: Theme.Onboarding.footer)
    }
}

private struct OnboardingPresetChip: View {
    let title: String
    let symbol: String
    let active: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(active ? Theme.text : Theme.tertiary)
                Text(title)
                    .font(Theme.smallDetail)
                    .foregroundStyle(active || hovering ? Theme.text : Theme.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 29)
            .background(active ? Theme.selected : (hovering ? Theme.hover : Theme.raised), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(active ? Theme.hairlineStrong : Theme.hairline, lineWidth: 1))
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
    }
}

private struct OnboardingConnectorTile: View {
    let template: ConnectorTemplate
    let selected: Bool
    let accentTint: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ConnectorIcon(template: template, size: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(template.name)
                        .font(Theme.bodyEmphasis)
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(template.summary)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: selected ? "checkmark.circle.fill" : "plus.circle")
                    .font(Theme.Glyph.connectorCheck)
                    .foregroundStyle(selected ? accentTint : (hovering ? Theme.secondary : Theme.tertiary))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(
                selected ? Theme.selected.opacity(0.65) : (hovering ? Theme.hover : Theme.raised),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(selected ? accentTint.opacity(0.55) : Theme.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
    }
}

/// One selectable brain row in first-run setup, with provider brand mark and hover feedback.
private struct OnboardingBrainRow: View {
    let name: String
    let subtitle: String
    let brand: String?
    let chosen: Bool
    let accentTint: Color
    let statusText: String
    let statusReady: Bool
    let showsSignIn: Bool
    let signingIn: Bool
    let onSelect: () -> Void
    let onSignIn: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onSelect) {
                HStack(spacing: 10) {
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                        .font(Theme.Glyph.selectionCheck)
                        .foregroundStyle(chosen ? accentTint : Theme.tertiary)
                    if let brand, let mark = BrandImages.menuImage(for: brand, side: 14) {
                        Image(nsImage: mark)
                            .renderingMode(mark.isTemplate ? .template : .original)
                            .foregroundStyle(Theme.secondary)
                            .frame(width: 16)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name)
                            .font(Theme.bodyEmphasis)
                            .foregroundStyle(Theme.text)
                        Text(subtitle)
                            .font(Theme.caption)
                            .foregroundStyle(Theme.tertiary)
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .clickable()

            if showsSignIn {
                Button(signingIn ? "Signing in…" : "Sign In", action: onSignIn)
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(signingIn)
            } else {
                Text(statusText)
                    .font(Theme.caption)
                    .foregroundStyle(statusReady ? Theme.tint(.sage) : Theme.tertiary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 5.5)
        .background((chosen ? Theme.selected.opacity(0.45) : Theme.hover.opacity(0.6)).shown(when: chosen || hovering))
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
    }
}
