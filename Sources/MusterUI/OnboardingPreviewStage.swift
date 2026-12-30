import AppKit
import MusterCore
import SwiftUI

/// Left half of the unified Onboarding Studio Card: live eye-tracking hero character with a soft
/// tint aura, one-shot ripple pulse on customization, and a contextual live preview card that
/// adapts cleanly across Steps 1–3 with zero background CPU loops.
struct OnboardingPreviewStage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let step: OnboardingView.Step
    let agent: Agent
    let provider: ProviderConfig?
    let providerReady: Bool
    let selectedConnectors: [ConnectorTemplate]
    let enableDaytona: Bool
    let heroPulse: Int
    let shuffleAngle: Double
    @Binding var showingCustomizer: Bool
    let customizerBinding: Binding<Agent>

    private var heroMood: AgentAvatar.Mood {
        switch step {
        case .teammate:
            return .idle
        case .brain:
            return .working
        case .connector:
            return (!selectedConnectors.isEmpty || enableDaytona) ? .happy : .idle
        }
    }

    var body: some View {
        let tintColor = Theme.tint(agent.tint)

        VStack(spacing: 0) {
            Spacer(minLength: 16)

            // Interactive hero centerpiece: live Core Animation eye-tracking + event-driven spring pop.
            OnboardingHeroFigure(
                agent: agent,
                mood: heroMood,
                tintColor: tintColor,
                canCustomize: step == .teammate,
                heroPulse: heroPulse,
                shuffleAngle: shuffleAngle,
                showingCustomizer: $showingCustomizer,
                customizerBinding: customizerBinding
            )

            // Live identity readout directly beneath the hero.
            VStack(spacing: 5) {
                Text(agent.name)
                    .font(Theme.display)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(agent.role.isEmpty ? "Runs the crew" : agent.role)
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                    if let provider {
                        Text("·")
                            .font(Theme.rowDetail)
                            .foregroundStyle(Theme.tertiary)
                        Text(provider.name)
                            .font(Theme.smallButton)
                            .foregroundStyle(tintColor)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.top, 14)

            Spacer(minLength: 20)

            // Contextual live preview card anchored cleanly at the bottom of the stage.
            ZStack {
                switch step {
                case .teammate:
                    TeammateLivePreviewCard(agent: agent)
                        .transition(cardTransition)
                case .brain:
                    BrainCrewPreviewCard(agent: agent, provider: provider, isReady: providerReady)
                        .transition(cardTransition)
                case .connector:
                    ToolsSafetyPreviewCard(
                        agent: agent,
                        connectors: selectedConnectors,
                        enableDaytona: enableDaytona
                    )
                    .transition(cardTransition)
                }
            }
            .animation(reduceMotion ? .easeOut(duration: 0.14) : Theme.settle, value: step)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // The window's own ground, with a light of dots behind the character that moves with each step.
            ZStack {
                Theme.canvas
                DotField(light: spotlight, moving: true)
                // The light dies out before the name, which reads on the plain ground.
                LinearGradient(
                    stops: [.init(color: Theme.canvas.opacity(0), location: 0.34), .init(color: Theme.canvas.opacity(0.94), location: 0.55),
                            .init(color: Theme.canvas, location: 0.66)],
                    startPoint: .top, endPoint: .bottom
                )
            }
        }
        .animation(reduceMotion ? nil : Theme.settle, value: agent.tint)
    }

    private var spotlight: DotLight {
        switch step {
        case .teammate: DotLight(x: 0.5, y: 0.22, reach: 0.62, strength: 0.7, ripple: 1)
        case .brain: DotLight(x: 1, y: 0.12, reach: 0.95, strength: 0.72, ripple: 1)
        case .connector: DotLight(x: 0, y: 0.1, reach: 0.9, strength: 0.72, ripple: 1)
        }
    }

    private var cardTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .opacity.combined(with: .offset(y: 10)).combined(with: .scale(scale: 0.98)),
                removal: .opacity.combined(with: .offset(y: -6))
            )
    }
}

// MARK: - Hero Avatar

private struct OnboardingHeroFigure: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let agent: Agent
    let mood: AgentAvatar.Mood
    let tintColor: Color
    let canCustomize: Bool
    let heroPulse: Int
    let shuffleAngle: Double
    @Binding var showingCustomizer: Bool
    let customizerBinding: Binding<Agent>

    @State private var hovering = false
    @State private var popScale: CGFloat = 1
    @State private var rippleScale: CGFloat = 1
    @State private var rippleOpacity: Double = 0

    var body: some View {
        Button {
            if canCustomize { showingCustomizer.toggle() }
        } label: {
            ZStack {
                // One-shot expanding ripple ring on customization (zero idle frames).
                Circle()
                    .strokeBorder(tintColor.opacity(rippleOpacity), lineWidth: 1.5)
                    .frame(width: 158, height: 158)
                    .scaleEffect(rippleScale)

                // The dots stop short of the character, so its outline stays clean against them.
                Circle()
                    .fill(RadialGradient(colors: [Theme.canvas, Theme.canvas.opacity(0)],
                                         center: .center, startRadius: 62, endRadius: 96))
                    .frame(width: 192, height: 192)
                    .opacity(hovering && canCustomize ? 0.8 : 1)

                AgentAvatar(agent: agent, size: 128, mood: mood)
                    .scaleEffect(popScale)
                    .rotationEffect(.degrees(reduceMotion ? 0 : shuffleAngle))
                    .overlay(alignment: .bottomTrailing) {
                        if canCustomize {
                            Image(systemName: "pencil")
                                .font(Theme.Glyph.editBadge)
                                .foregroundStyle(Theme.userText)
                                .frame(width: 24, height: 24)
                                .background(Theme.userBubble, in: Circle())
                                .overlay(Circle().strokeBorder(Theme.canvas, lineWidth: 2))
                                .offset(x: 4, y: 2)
                        }
                    }
            }
            .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        // Not `.disabled`: that greys the character out for the rest of the way.
        .allowsHitTesting(canCustomize)
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable(canCustomize)
        .help(canCustomize ? "Click to customize style, eyes, shape, and color" : "")
        .popover(isPresented: $showingCustomizer, arrowEdge: .trailing) {
            AvatarCustomizerPopover(agent: customizerBinding)
        }
        .onChange(of: heroPulse) { _, _ in
            guard !reduceMotion else { return }
            popScale = 0.90
            rippleScale = 0.94
            rippleOpacity = 0.48
            withAnimation(Theme.settle) {
                popScale = 1.0
            }
            withAnimation(.easeOut(duration: 0.42)) {
                rippleScale = 1.24
                rippleOpacity = 0
            }
        }
    }
}

// MARK: - Step 1: Live Sidebar & Welcome Bubble Preview

/// Shows the person how their teammate will actually look in the sidebar and chat thread as they edit.
private struct TeammateLivePreviewCard: View {
    let agent: Agent

    private var greeting: String {
        let focus = agent.role.trimmingCharacters(in: .whitespacesAndNewlines)
        if focus.isEmpty || focus.caseInsensitiveCompare("Runs the crew") == .orderedSame {
            return "Hey! I’m \(agent.name), ready to help you run the crew whenever you are."
        }
        return "Hey! I’m \(agent.name), focused on \(focus) and ready whenever you are."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Miniature sidebar row preview
            HStack(spacing: 9) {
                AgentAvatar(agent: agent, size: 28, gaze: .zero)
                    .environment(\.avatarsStill, true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(agent.name)
                            .font(Theme.rowTitle)
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        Text(agent.role.isEmpty ? "Teammate" : agent.role)
                            .font(Theme.tag)
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Theme.hover, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                    Text("Ready on your Mac")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.tertiary)
                }
                Spacer(minLength: 0)
                Circle()
                    .fill(Theme.tint(.sage))
                    .frame(width: 6, height: 6)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Theme.canvas.opacity(0.85), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))

            // Miniature chat bubble preview
            HStack(alignment: .top, spacing: 8) {
                AgentAvatar(agent: agent, size: 22, gaze: .zero)
                    .environment(\.avatarsStill, true)
                    .padding(.top, 2)
                Text(greeting)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.canvas.opacity(0.85), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.raised.opacity(0.82), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

// MARK: - Step 2: Selected Brain + Multi-Model Room Preview

/// Highlights Muster's signature idea: every teammate runs on its own brain and collaborates in Rooms.
private struct BrainCrewPreviewCard: View {
    private static let peerA = Agent(
        id: UUID(uuidString: "0B0A1D00-0000-4000-8000-0000000000A1")!,
        name: "Reviewer", providerID: ChatGPTPlan.providerID, model: "claude-opus-4-6",
        tint: .iris, look: .cat, eyeStyle: .focused
    )
    private static let peerB = Agent(
        id: UUID(uuidString: "0B0A1D00-0000-4000-8000-0000000000B2")!,
        name: "Scout", providerID: ChatGPTPlan.providerID, model: "grok-4",
        tint: .amber, look: .sprout, eyeStyle: .curious
    )

    let agent: Agent
    let provider: ProviderConfig?
    let isReady: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                if let brand = provider?.brand, let mark = BrandImages.menuImage(for: brand, side: 15) {
                    Image(nsImage: mark)
                        .renderingMode(mark.isTemplate ? .template : .original)
                        .foregroundStyle(Theme.text)
                } else {
                    Image(systemName: "cpu")
                        .font(Theme.Glyph.panelRow)
                        .foregroundStyle(Theme.secondary)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(provider?.name ?? "Choose a brain")
                        .font(Theme.rowTitle)
                        .foregroundStyle(Theme.text)
                    Text(ModelName.display(provider?.defaultModel ?? ""))
                        .font(Theme.caption)
                        .foregroundStyle(Theme.tertiary)
                }
                Spacer(minLength: 4)
                Text(isReady ? "Ready" : "Add key")
                    .font(Theme.tag)
                    .foregroundStyle(isReady ? Theme.tint(.sage) : Theme.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(isReady ? Theme.tint(.sage).opacity(0.14) : Theme.hover, in: Capsule())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.canvas.opacity(0.85), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))

            VStack(alignment: .leading, spacing: 8) {
                Text("MIX MODELS IN ONE ROOM")
                    .font(Theme.menuSection)
                    .foregroundStyle(Theme.tertiary)

                WrapFlowLayout(spacing: 6) {
                    CrewPill(agent: agent, label: provider?.name ?? "Brain")
                    CrewPill(agent: Self.peerA, label: provider?.brand == "claude" ? "GPT" : "Claude")
                    CrewPill(agent: Self.peerB, label: provider?.brand == "xai" ? "Gemini" : "Grok")
                }

                Text("Each teammate runs on its own provider and hands off work with @mentions.")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.canvas.opacity(0.65), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.raised.opacity(0.82), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
        .environment(\.avatarsStill, true)
    }
}

private struct CrewPill: View {
    let agent: Agent
    let label: String

    var body: some View {
        HStack(spacing: 5) {
            AgentAvatar(agent: agent, size: 18, gaze: .zero)
            Text(label)
                .font(Theme.caption)
                .foregroundStyle(Theme.text)
                .fixedSize()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Theme.raised, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

// MARK: - Step 3: Live Connected Tools + Local Safety Preview

/// Reflects the exact connectors and cloud computer toggled on, plus Muster's approval-first promise.
private struct ToolsSafetyPreviewCard: View {
    let agent: Agent
    let connectors: [ConnectorTemplate]
    let enableDaytona: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                Text("EQUIPPED FOR \(agent.name.uppercased())")
                    .font(Theme.menuSection)
                    .foregroundStyle(Theme.tertiary)

                if connectors.isEmpty && !enableDaytona {
                    Text("Local workspace files & memory ready out of the box. Pick any connector on the right to expand.")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    WrapFlowLayout(spacing: 6) {
                        ForEach(connectors) { template in
                            HStack(spacing: 5) {
                                ConnectorIcon(template: template, size: 14)
                                Text(template.name)
                                    .font(Theme.caption)
                                    .foregroundStyle(Theme.text)
                                    .fixedSize()
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Theme.raised, in: Capsule())
                            .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
                            .transition(.scale(scale: 0.9).combined(with: .opacity))
                        }
                        if enableDaytona {
                            HStack(spacing: 5) {
                                Image(systemName: "cloud.fill")
                                    .font(Theme.Glyph.smallButton)
                                    .foregroundStyle(Theme.tint(.sky))
                                Text("Daytona cloud computer")
                                    .font(Theme.caption)
                                    .foregroundStyle(Theme.text)
                                    .fixedSize()
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Theme.tint(.sky).opacity(0.12), in: Capsule())
                            .overlay(Capsule().strokeBorder(Theme.tint(.sky).opacity(0.35), lineWidth: 1))
                            .transition(.scale(scale: 0.9).combined(with: .opacity))
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.canvas.opacity(0.85), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))

            HStack(alignment: .top, spacing: 9) {
                Image(systemName: "checkmark.shield.fill")
                    .font(Theme.Glyph.service)
                    .foregroundStyle(Theme.tint(.sage))
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text("You stay in control")
                        .font(Theme.rowTitle)
                        .foregroundStyle(Theme.text)
                    Text("Keys stay in macOS Keychain. Sending messages, running commands, or cloud VMs ask your OK in chat, unless you give full access.")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.canvas.opacity(0.65), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.raised.opacity(0.82), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

/// True horizontal wrapping flow layout so connector and crew pills size naturally without ever truncating.
struct WrapFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            usedWidth = max(usedWidth, min(maxWidth, x - spacing))
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: usedWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
