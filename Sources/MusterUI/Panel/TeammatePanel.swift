import MusterCore
import SwiftUI

/// Beside the chat: the teammate at a glance, what it has made, or its settings, edited in place.
struct TeammatePanel: View {
    // Keep the old raw value so a saved Work selection upgrades directly to Computer.
    enum Tab: String { case overview, computer = "work", settings }

    let agent: Agent
    let isWorking: Bool
    var width = Double(Theme.panelWidth)
    /// Snapshots pass a fixed moment; the real clock otherwise.
    var now: Date?
    let onEdit: () -> Void
    /// Brings one of the chat's messages into view.
    var onReveal: (UUID) -> Void = { _ in }
    @AppStorage("teammatePanelTab") private var tab: Tab = .overview
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            PanelTabs(tab: $tab)
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 4)
            Group {
                switch tab {
                case .overview: TeammateOverview(agent: agent, isWorking: isWorking, onEdit: { tab = .settings }, onReveal: onReveal)
                case .computer: TeammateComputer(agent: agent)
                // A teammate picked in the sidebar brings its own settings.
                case .settings: TeammateSettings(agent: agent, onMore: onEdit).id(agent.id)
                }
            }
            .transition(.subpage(reduceMotion: reduceMotion))
            .id(tab)
        }
        .animation(Theme.page, value: tab)
        .frame(width: width)
        .background(Theme.sidebar)
    }
}

/// The hairline between the chat and the panel, and the handle that widens the panel: a wider
/// strip than it looks, the resize pointer over it, a double click back to the usual width.
struct PanelEdge: View {
    @Binding var width: Double
    @State private var start: Double?
    @State private var hovering = false

    var body: some View {
        Rectangle()
            .fill(hovering || start != nil ? Theme.hairlineStrong : Theme.hairline)
            .frame(width: 1)
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .onHover { hovering = $0 }
                    .resizePointer()
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { drag in
                                let from = start ?? width
                                start = from
                                // Dragging left widens: the panel grows into the chat.
                                width = min(max(from - drag.translation.width, Theme.panelWidthRange.lowerBound),
                                            Theme.panelWidthRange.upperBound)
                            }
                            .onEnded { _ in start = nil }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(Theme.settle) { width = Double(Theme.panelWidth) }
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

/// Two quiet tabs at the top of the panel.
private struct PanelTabs: View {
    @Binding var tab: TeammatePanel.Tab
    /// The selected tab's pill slides to the other one instead of jumping.
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 2) {
            ForEach([(TeammatePanel.Tab.overview, "Overview"), (.computer, "Computer"), (.settings, "Settings")], id: \.0) { value, title in
                Button { tab = value } label: {
                    Text(title)
                        .font(Theme.control)
                        .foregroundStyle(tab == value ? Theme.text : Theme.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .background {
                            if tab == value {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Theme.selected)
                                    .matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
            }
        }
        .padding(2)
        .glassSurface(RoundedRectangle(cornerRadius: 9, style: .continuous), fallback: Theme.hover)
    }
}
