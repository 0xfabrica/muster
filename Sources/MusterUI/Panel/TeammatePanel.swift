import MusterCore
import SwiftUI

/// Minimal right-side inspector for a teammate: gear & close in the top bar, centered 3D avatar
/// with a two-pill Overview | Work switcher, and clean subpages for Settings and Computer.
struct TeammatePanel: View {
    enum Tab: String { case overview, work, computer, settings }

    @Environment(AppModel.self) private var model
    let agent: Agent
    let isWorking: Bool
    var width = Double(Theme.panelWidth)
    /// Snapshots pass a fixed moment; the real clock otherwise.
    var now: Date?
    let onEdit: () -> Void
    var onClose: (() -> Void)? = nil
    /// Brings one of the chat's messages into view.
    var onReveal: (UUID) -> Void = { _ in }
    @AppStorage("teammatePanelTab") private var tab: Tab = .overview
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var patted = false

    private var isSubpage: Bool { tab == .settings || tab == .computer }

    var body: some View {
        VStack(spacing: 0) {
            topBar

            if !isSubpage {
                heroHeader
            }

            Group {
                switch tab {
                case .overview:
                    TeammateOverview(
                        agent: agent,
                        isWorking: isWorking,
                        onEdit: { tab = .settings },
                        onOpenComputer: { tab = .computer },
                        onReveal: onReveal
                    )
                case .work:
                    TeammateWorkView(agent: agent, now: now, onReveal: onReveal)
                case .computer:
                    TeammateComputer(agent: agent)
                case .settings:
                    TeammateSettings(agent: agent, onMore: onEdit).id(agent.id)
                }
            }
            .transition(.subpage(reduceMotion: reduceMotion))
            .id(tab)
        }
        .animation(reduceMotion ? nil : Theme.page, value: tab)
        .frame(width: width)
        .background(Theme.sidebar)
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            if isSubpage {
                Button {
                    tab = .overview
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(Theme.Glyph.chevron)
                        Text(tab == .settings ? "Settings" : "Computer")
                            .font(Theme.rowTitle)
                    }
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.quiet)
                .help("Back to \(agent.name)")
            } else {
                PanelRoundButton(symbol: "gearshape", help: "\(agent.name) settings") {
                    tab = .settings
                }
            }

            Spacer()

            if let onClose {
                PanelRoundButton(symbol: "xmark", help: "Close panel", action: onClose)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: Theme.titleBand)
        .background(WindowDragArea())
    }

    /// Centered 3D avatar, name, and compact Overview | Work pill switcher.
    private var heroHeader: some View {
        VStack(spacing: 6) {
            AgentAvatar(agent: agent, size: 76, mood: isWorking ? .working : patted ? .happy : .idle)
                .padding(.bottom, 2)
                .contentShape(Circle())
                .onTapGesture { patted = true }
                .settles($patted, to: false, after: 1.2)
                .clickable()

            Text(agent.name)
                .font(Theme.panelName)
                .foregroundStyle(Theme.text)
                .lineLimit(1)

            let provider = model.provider(agent.providerID)
            HStack(spacing: 5) {
                if let brand = provider?.brand, let mark = BrandImages.menuImage(for: brand, side: 11) {
                    Image(nsImage: mark).renderingMode(mark.isTemplate ? .template : .original)
                }
                Text(ModelName.display(agent.model))
            }
            .font(Theme.smallDetail)
            .foregroundStyle(Theme.tertiary)
            .help(provider.map { "\(agent.model) via \($0.name)" } ?? agent.model)

            PanelModeSwitch(tab: $tab)
                .padding(.top, 8)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .gazeBlock()
    }
}

/// Minimal circular icon control for the panel's top bar (Settings gear & Close X).
private struct PanelRoundButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(Theme.Glyph.panelRow)
                .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                .frame(width: 28, height: 28)
                .background(hovering ? Theme.selected : Theme.raised, in: Circle())
                .overlay(Circle().strokeBorder(Theme.hairline, lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Centered two-option pill switcher (`Overview` | `Work`) directly under the teammate's name.
private struct PanelModeSwitch: View {
    @Binding var tab: TeammatePanel.Tab
    @Namespace private var pill
    @State private var hovered: TeammatePanel.Tab?

    var body: some View {
        HStack(spacing: 4) {
            ForEach([(TeammatePanel.Tab.overview, "Overview"), (.work, "Work")], id: \.0) { value, title in
                let active = tab == value
                Button { tab = value } label: {
                    Text(title)
                        .font(Theme.control)
                        .foregroundStyle(active || hovered == value ? Theme.text : Theme.secondary)
                        .padding(.horizontal, 14)
                        .frame(height: 28)
                        .background {
                            if active {
                                Capsule()
                                    .fill(Theme.selected)
                                    .matchedGeometryEffect(id: "modePill", in: pill)
                            } else if hovered == value {
                                Capsule().fill(Theme.hover)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(PressableStyle())
                .onHover { inside in
                    if inside { hovered = value }
                    else if hovered == value { hovered = nil }
                }
                .animation(Theme.quick, value: hovered)
                .clickable()
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }
}

/// Resizing the window must never replace a width the person chose by dragging.
struct PanelLayout: Equatable {
    let width: Double
    let overlaysChat: Bool
    let range: ClosedRange<Double>

    init(available: Double, preferred: Double?) {
        let limits = Theme.panelWidthRange
        let space = available - Theme.panelDivider
        overlaysChat = space < Theme.chatMinimum + limits.lowerBound
        let maximum = overlaysChat ? Theme.panelWidth : min(limits.upperBound, space - Theme.chatMinimum)
        range = limits.lowerBound...maximum
        let automatic = min(Theme.panelWide, max(Theme.panelWidth, space - Theme.readingWidth))
        width = min(max(preferred ?? automatic, limits.lowerBound), maximum)
    }
}

/// The hairline between the chat and the panel, and the handle that widens the panel: a wider
/// strip than it looks, the resize pointer over it, a double click back to the usual width.
struct PanelEdge: View {
    let layout: PanelLayout
    @Binding var preferred: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start: Double?
    @State private var hovering = false

    var body: some View {
        Rectangle()
            .fill(hovering || start != nil ? Theme.hairlineStrong : Theme.hairline)
            .frame(width: Theme.panelDivider)
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .onHover { hovering = $0 }
                    .resizePointer()
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { drag in
                                let from = start ?? layout.width
                                start = from
                                // Dragging left widens: the panel grows into the chat.
                                preferred = min(max(from - drag.translation.width, layout.range.lowerBound),
                                                layout.range.upperBound)
                            }
                            .onEnded { _ in start = nil }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(reduceMotion ? nil : Theme.settle) { preferred = nil }
                    }
            }
            .zIndex(1)
            .animation(Theme.quick, value: hovering)
            .help("Drag to resize")
    }
}

extension View {
    /// The left-right resize pointer. macOS 15 and later; on 14 the arrow stays.
    @ViewBuilder
    func resizePointer() -> some View {
        if #available(macOS 15, *) {
            pointerStyle(.columnResize)
        } else {
            self
        }
    }
}
