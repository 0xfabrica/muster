import MusterCore
import SwiftUI

/// One quiet card above the crew in the sidebar listing everything currently waiting for the
/// person across every teammate: pending approvals, held handoff answers, blocked or
/// needs-decision handoffs (ADR 0054), step-limit stops, and open choice cards.
///
/// Takes zero space when nothing waits.
struct AttentionStrip: View, Equatable {
    let items: [AttentionItem]
    let agents: [UUID: Agent]
    let onSelect: (AttentionItem) -> Void
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static func == (lhs: AttentionStrip, rhs: AttentionStrip) -> Bool {
        lhs.items == rhs.items && lhs.agents == rhs.agents
    }

    private var shown: [AttentionItem] {
        expanded ? items : Array(items.prefix(3))
    }

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    PulseDot(color: Theme.tint(.amber), pulsing: items.contains { $0.kind == .approval || $0.kind == .heldHandoff }, size: 6)
                    Text("Waiting for you")
                        .font(Theme.menuSection)
                        .foregroundStyle(Theme.secondary)
                    Spacer(minLength: 4)
                    Text("\(items.count)")
                        .font(Theme.count)
                        .foregroundStyle(Theme.tint(.amber))
                        .padding(.horizontal, 6)
                        .frame(height: 16)
                        .background(Theme.tint(.amber).opacity(0.14), in: Capsule())
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 4)

                ForEach(shown) { item in
                    AttentionRow(item: item, agent: agents[item.agentID]) {
                        onSelect(item)
                    }
                }

                if items.count > 3 {
                    Button {
                        withAnimation(reduceMotion ? nil : Theme.settle) { expanded.toggle() }
                    } label: {
                        Text(expanded ? "Show fewer" : "Show \(items.count - 3) more")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .frame(height: 24)
                    }
                    .buttonStyle(.quiet)
                }
            }
            .padding(.bottom, 6)
            .background(Theme.raised.opacity(0.85), in: RoundedRectangle(cornerRadius: Theme.rowRadius + 2, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.rowRadius + 2, style: .continuous)
                    .strokeBorder(Theme.tint(.amber).opacity(0.28), lineWidth: 1)
            )
            .padding(.horizontal, 8)
            .padding(.bottom, 8)
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }
}

private struct AttentionRow: View {
    let item: AttentionItem
    let agent: Agent?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let agent {
                    AgentAvatar(agent: agent, size: 22, mood: .idle, gaze: CGPoint(x: 0, y: -0.6))
                } else {
                    Image(systemName: item.kind.symbol)
                        .font(Theme.Glyph.panelRow)
                        .foregroundStyle(Theme.tint(.amber))
                        .frame(width: 22, height: 22)
                }
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(item.title)
                            .font(Theme.memberName)
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        Text(item.kind.label)
                            .font(Theme.tag)
                            .foregroundStyle(Theme.tint(.amber))
                            .lineLimit(1)
                    }
                    Text(item.detail)
                        .font(Theme.smallDetail)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 2)
                Image(systemName: "chevron.right")
                    .font(Theme.Glyph.chevron)
                    .foregroundStyle(Theme.tertiary)
                    .opacity(hovering ? 1 : 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(hovering ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: Theme.rowRadius - 2, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .padding(.horizontal, 4)
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .help("\(item.title) · \(item.kind.label): \(item.detail)")
        .accessibilityElement(children: .combine)
    }
}
