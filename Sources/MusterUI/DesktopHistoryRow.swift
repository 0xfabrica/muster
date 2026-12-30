import MusterCore
import SwiftUI

/// The compact transcript and its step details share one disclosure control.
struct DesktopHistoryRow: View {
    let title: String
    let icon: String
    let detail: String
    var grouped = false
    var status: Activity.Status = .done
    let open: Bool
    let toggle: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(Theme.Glyph.calloutIcon)
                    .foregroundStyle(Theme.secondary)
                    .frame(width: Theme.Render.historyIcon, height: Theme.Render.historyIcon)
                    .background(grouped ? Theme.Render.surface : Theme.hairline, in: Circle())
                Text(title).font(Theme.cardTitle).foregroundStyle(Theme.text)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Text(detail).font(Theme.meta).foregroundStyle(Theme.secondary)
                    .lineLimit(1).layoutPriority(grouped ? 1 : -1)
                if status == .failed {
                    Label("Failed", systemImage: "exclamationmark.circle.fill")
                        .foregroundStyle(Theme.danger).fixedSize()
                } else if status == .denied {
                    Label("Denied", systemImage: "nosign").foregroundStyle(Theme.secondary).fixedSize()
                } else {
                    Image(systemName: "checkmark").foregroundStyle(Theme.tint(.sage))
                        .accessibilityLabel("Done")
                }
                Image(systemName: "chevron.right").font(Theme.Glyph.rowChevron)
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .foregroundStyle(hovered ? Theme.text : Theme.secondary)
            }
            .font(Theme.caption)
            .padding(.horizontal, Theme.Render.inset)
            .frame(maxWidth: Theme.cardWidth)
            .frame(height: Theme.Render.historyHeight)
            .background((hovered ? Theme.hairlineStrong : Theme.hairline).shown(when: hovered || open || grouped),
                        in: RoundedRectangle(cornerRadius: Theme.rowRadius))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle()).clickable()
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : Theme.quick, value: hovered)
        .accessibilityValue(open ? "Expanded" : "Collapsed")
        .help(open ? "Hide details" : "Show details")
    }
}
