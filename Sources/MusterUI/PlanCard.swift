import MusterCore
import SwiftUI

/// The steps a teammate wrote for the job it is on, ticked off as it goes (ADR 0033). One row per
/// step: the glyph says where it stands, and the row keeps its height when that changes.
struct PlanCard: View {
    let plan: Plan
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            header
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(plan.items.enumerated()), id: \.offset) { _, item in
                    row(item)
                        // Only the colours change when a status does: nothing resizes, and Reduce
                        // Motion keeps even that still.
                        .animation(reduceMotion ? nil : Theme.settle, value: item.status)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: Theme.cardWidth, alignment: .leading)
        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.hairlineStrong, lineWidth: 1)
        }
        .textSelection(.enabled)
    }

    /// "Plan", then how far it has got. The step in progress is lit in the list, so it is not named twice.
    private var header: some View {
        HStack(spacing: 7) {
            Text("Plan")
                .font(Theme.cardHeader)
                .foregroundStyle(Theme.secondary)
            Spacer(minLength: 8)
            Text("\(plan.completedCount) of \(plan.items.count)")
                .font(Theme.meta)
                .foregroundStyle(Theme.tertiary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    /// A fixed 16 pt frame holds every status, so a step that moves on does not shift the line.
    private func row(_ item: Plan.Item) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol(for: item.status))
                .font(Theme.Glyph.planItem)
                .foregroundStyle(glyphColor(for: item.status))
                .frame(width: 16, height: 17)
                .accessibilityHidden(true)
            Text(item.text)
                .font(Theme.body)
                .foregroundStyle(textColor(for: item.status))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 20, alignment: .top)
    }

    private func symbol(for status: Plan.Status) -> String {
        switch status {
        case .pending: "circle"
        case .inProgress: "circle.dotted"
        case .completed: "checkmark.circle.fill"
        }
    }

    /// The step being worked on is the brightest thing in the card.
    private func glyphColor(for status: Plan.Status) -> Color {
        switch status {
        case .pending: Theme.tertiary
        case .inProgress: Theme.text
        case .completed: Theme.tertiary
        }
    }

    /// Finished lines are dimmed, never struck through: the card stays calm to read.
    private func textColor(for status: Plan.Status) -> Color {
        switch status {
        case .pending: Theme.secondary
        case .inProgress: Theme.text
        case .completed: Theme.tertiary
        }
    }
}
