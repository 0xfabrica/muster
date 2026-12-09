import AppKit
import MusterCore
import SwiftUI

/// A pull-request merge/ship decision card. Shows Approve and Deny while pending, then folds
/// into a compact record that updates automatically to Shipped once merged on GitHub.
struct ShipPRCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let message: ChatMessage
    let shipPR: ShipPR
    let agentID: UUID
    @State private var expandedWhenSettled = false
    @State private var hoveringCompact = false
    @State private var hoveringFull = false
    @State private var refreshing = false

    private var waiting: Bool { shipPR.isWaiting }

    var body: some View {
        Group {
            if !waiting && !expandedWhenSettled {
                settledCard
            } else {
                fullCard
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? nil : Theme.settle, value: shipPR.status)
        .animation(reduceMotion ? nil : Theme.settle, value: expandedWhenSettled)
    }

    private var fullCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "arrow.triangle.merge")
                    .font(Theme.Glyph.shipPR)
                    .foregroundStyle(waiting ? Theme.tint(.amber) : statusColor)
                Text(waiting ? "Ship PR" : statusTitle)
                    .font(Theme.cardHeader)
                    .foregroundStyle(waiting ? Theme.secondary : statusColor)

                if let url = shipPR.url {
                    Button { NSWorkspace.shared.open(url) } label: {
                        Text(shipPR.slug)
                            .font(Theme.meta)
                            .foregroundStyle(Theme.reference)
                    }
                    .buttonStyle(TextLinkStyle())
                    .help("Open \(shipPR.slug) on GitHub")
                } else {
                    Text(shipPR.slug)
                        .font(Theme.meta)
                        .foregroundStyle(Theme.tertiary)
                }

                Spacer(minLength: 6)

                if let sha = shipPR.shortSHA {
                    Text(sha)
                        .font(Theme.codeFont)
                        .foregroundStyle(Theme.tertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }

                if !shipPR.isTerminal {
                    Button {
                        guard !refreshing else { return }
                        refreshing = true
                        Task {
                            await model.refreshShipPR(message.id, in: agentID)
                            refreshing = false
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(Theme.Glyph.refresh)
                            .foregroundStyle(Theme.tertiary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .opacity(hoveringFull || refreshing ? 1 : 0)
                    .clickable()
                    .help("Check GitHub status now")
                }

                if waiting {
                    Button { model.dismissShipPR(message.id, of: agentID) } label: {
                        Image(systemName: "xmark")
                            .font(Theme.Glyph.dismiss)
                            .foregroundStyle(Theme.tertiary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .opacity(hoveringFull ? 1 : 0)
                    .clickable()
                    .help("Dismiss card")
                } else {
                    Button { expandedWhenSettled = false } label: {
                        Image(systemName: "chevron.up")
                            .font(Theme.Glyph.chevron)
                            .foregroundStyle(Theme.tertiary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .clickable()
                    .help("Collapse")
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(shipPR.title)
                    .font(Theme.bodyEmphasis)
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                if let summary = shipPR.summary, !summary.isEmpty {
                    Text(summary)
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let note = shipPR.note, !note.isEmpty {
                    Text(note)
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if waiting {
                HStack(spacing: 8) {
                    Button("Approve") {
                        model.resolveShipPR(message.id, of: agentID, approve: true)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .help("Approve shipping \(shipPR.slug) (⌥⌘↩)")

                    Button("Deny") {
                        model.resolveShipPR(message.id, of: agentID, approve: false)
                    }
                    .buttonStyle(SecondaryButtonStyle())
                    .help("Deny shipping \(shipPR.slug) (⌥⌘⌫)")

                    Spacer(minLength: 0)
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: Theme.cardWidth, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Theme.canvas)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(waiting ? Theme.secondary.opacity(0.45) : Theme.hairlineStrong, lineWidth: 1)
        )
        .onHover { hoveringFull = $0 }
        .animation(Theme.quick, value: hoveringFull)
    }

    private var settledCard: some View {
        Button {
            expandedWhenSettled = true
        } label: {
            HStack(alignment: .center, spacing: 10) {
                statusGlyph
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(statusTitle)
                            .font(Theme.caption.weight(.medium))
                            .foregroundStyle(statusColor)
                        Text(shipPR.slug)
                            .font(Theme.meta)
                            .foregroundStyle(Theme.tertiary)
                        if let sha = shipPR.shortSHA {
                            Text(sha)
                                .font(Theme.codeFont)
                                .foregroundStyle(Theme.tertiary)
                        }
                    }
                    Text(shipPR.note?.isEmpty == false ? "\(shipPR.title) · \(shipPR.note!)" : shipPR.title)
                        .font(Theme.rowDetail)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.down")
                    .font(Theme.Glyph.chevron)
                    .foregroundStyle(hoveringCompact ? Theme.secondary : Theme.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: Theme.cardWidth, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(hoveringCompact ? Theme.hover : Theme.raised.opacity(0.75))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .onHover { hoveringCompact = $0 }
        .animation(Theme.quick, value: hoveringCompact)
        .clickable()
        .help("Show pull request details")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(statusTitle): \(shipPR.slug) \(shipPR.title)")
    }

    @ViewBuilder
    private var statusGlyph: some View {
        switch shipPR.status {
        case .shipped, .approved:
            Image(systemName: "checkmark")
                .font(Theme.Glyph.settledBadge)
                .foregroundStyle(Theme.added)
                .frame(width: 20, height: 20)
                .background(Theme.added.opacity(0.14), in: Circle())
        case .changesRequested:
            Image(systemName: "text.bubble")
                .font(Theme.Glyph.settledBadge)
                .foregroundStyle(Theme.tint(.amber))
                .frame(width: 20, height: 20)
                .background(Theme.tint(.amber).opacity(0.14), in: Circle())
        case .denied:
            Image(systemName: "xmark")
                .font(Theme.Glyph.settledBadge)
                .foregroundStyle(Theme.secondary)
                .frame(width: 20, height: 20)
                .background(Theme.hover, in: Circle())
        case .superseded:
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(Theme.Glyph.settledBadge)
                .foregroundStyle(Theme.tertiary)
                .frame(width: 20, height: 20)
                .background(Theme.hover, in: Circle())
        case .closed, .pending:
            Image(systemName: "minus")
                .font(Theme.Glyph.settledBadge)
                .foregroundStyle(Theme.tertiary)
                .frame(width: 20, height: 20)
                .background(Theme.hover, in: Circle())
        }
    }

    private var statusTitle: String {
        switch shipPR.status {
        case .pending: "Ship PR"
        case .approved: "Approved"
        case .denied: "Denied"
        case .changesRequested: "Changes requested"
        case .superseded: "Superseded"
        case .shipped: "Shipped"
        case .closed: "Closed"
        }
    }

    private var statusColor: Color {
        switch shipPR.status {
        case .shipped, .approved: Theme.added
        case .changesRequested, .pending: Theme.tint(.amber)
        case .denied: Theme.secondary
        case .superseded, .closed: Theme.tertiary
        }
    }
}
