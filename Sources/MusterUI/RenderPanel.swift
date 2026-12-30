import SwiftUI

extension View {
    func renderPanel() -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Render.radius, style: .continuous)
        return background(Theme.Render.surface)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Theme.hairlineStrong).allowsHitTesting(false) }
    }
}

struct RenderBar<Actions: View>: View {
    let title: String
    let icon: String
    var detail: String = ""
    var sheet = false
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(Theme.secondary).accessibilityHidden(true)
            Text(title).font(Theme.cardTitle).foregroundStyle(Theme.text).lineLimit(1)
            if !detail.isEmpty {
                Text(detail).font(Theme.caption).foregroundStyle(Theme.secondary)
                    .monospacedDigit().lineLimit(1).truncationMode(.middle).layoutPriority(-1)
            }
            Spacer(minLength: 0)
            HStack(spacing: 3) { actions() }.fixedSize()
        }
        .font(Theme.cardHeader)
        .padding(.leading, Theme.Render.inset)
        .padding(.trailing, sheet ? Theme.Render.inset : 5)
        .frame(height: sheet ? Theme.Render.sheetBar : Theme.Render.bar)
        // A rectangle, not a plain color: inside a scroll view macOS rounds a color's corners.
        .background { Rectangle().fill(Theme.Render.toolbar) }
        .overlay(alignment: .bottom) { Divider() }
        .textSelection(.disabled)
    }
}

/// Keep feedback local to the control so hovering never redraws a document or player.
struct RenderAction: View {
    let title: String
    let icon: String
    var active = false
    var confirmed = false
    var confirmation = "Copied"
    var showTitle = false
    /// Smaller and quieter, for actions that sit beside content rather than in a toolbar.
    var compact = false
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: compact ? 3 : 5) {
                Image(systemName: confirmed ? "checkmark" : icon)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .font(compact ? Theme.Table.actionIcon : Theme.Render.actionIcon)
                if showTitle { Text(title).font(compact ? Theme.caption : Theme.smallButton) }
            }
            .foregroundStyle(confirmed ? Theme.tint(.sage) : active || hovered ? Theme.text : Theme.secondary)
            .padding(.horizontal, showTitle ? (compact ? 6 : 8) : 0)
            .frame(minWidth: compact ? Theme.Table.action : Theme.Render.action,
                   minHeight: compact ? Theme.Table.action : Theme.Render.action)
            .background(Theme.hairlineStrong.shown(when: active || hovered), in: RoundedRectangle(cornerRadius: compact ? 6 : 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle()).clickable()
        .onHover { hovered = $0 }
        .help(confirmed ? confirmation : title)
        .accessibilityLabel(confirmed ? confirmation : title)
        .accessibilityAddTraits(active ? .isSelected : [])
        .animation(reduceMotion ? nil : Theme.quick, value: hovered)
        .animation(reduceMotion ? nil : Theme.settle, value: confirmed)
    }
}
