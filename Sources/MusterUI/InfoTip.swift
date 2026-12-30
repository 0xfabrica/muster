import MusterCore
import SwiftUI

/// A quiet info glyph that opens the whole rule when clicked, for a control whose note has to stay
/// short. A control before the click: it takes the pointing hand and brightens under the pointer.
struct InfoTip: View {
    let title: String
    let text: String
    @State private var shows = false
    @State private var hovering = false

    var body: some View {
        Button { shows = true } label: {
            Image(systemName: "info.circle")
                .font(Theme.Glyph.info)
                .foregroundStyle(hovering ? Theme.text : Theme.tertiary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .onHover { hovering = $0 }
        .animation(Theme.quick, value: hovering)
        .clickable()
        .help(title)
        .accessibilityLabel(title)
        .popover(isPresented: $shows, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(Theme.rowTitle)
                    .foregroundStyle(Theme.text)
                Text(text)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(width: Theme.tipWidth, alignment: .leading)
        }
    }
}

/// The words that explain a brain's sign-in, and the full-access rule that comes with Claude Code.
enum BrainAccessCopy {
    static let title = "Claude Code and full access"

    static let explanation = """
    Claude Code answers with your Claude plan through your Claude Code sign-in. Muster always \
    gives it full access: when the teammate has a project, Muster starts it there with its own \
    tools and without approval prompts, so it can write code and run the project's checks. If you \
    want every command to ask first, use the Anthropic provider with an API key: it is billed per \
    token, and Muster's tools run behind its approvals.
    """

    static let summary = """
    Claude Code only runs with full access: it is the one way your Claude plan writes code here. \
    For approvals, use the Anthropic API key provider.
    """
}

/// The note under a brain picker: what its sign-in means, and, for Claude Code, the full-access rule.
struct BrainAccessNote: View {
    let brain: LocalBrain

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Text(note)
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if brain.requiresFullAccess {
                InfoTip(title: BrainAccessCopy.title, text: BrainAccessCopy.explanation)
            }
        }
    }

    private var note: String {
        if brain.requiresFullAccess {
            "Runs on your own \(brain.name) sign-in, personal use only. Full access stays on: with a project it works there with its own tools. For approvals, use the Anthropic API key."
        } else {
            "Runs on your own \(brain.name) sign-in, on this Mac. For your personal use only."
        }
    }
}

/// Quiet notice when switching a teammate's brain on an active thread: the new brain has no
/// prompt cache for this conversation, so it re-reads the active window as fresh input tokens
/// on its next reply.
struct BrainSwitchNotice: View {
    let impact: BrainSwitchImpact
    /// Highlighted in amber once the person picks a different brain; calm secondary proactively.
    var emphasized = false
    var onCompact: (() -> Void)?

    var body: some View {
        if impact.isSignificant {
            let place = impact.isRoom ? "this room" : "this conversation"
            let approx = UsageSettings.short(impact.tokens)
            let turnsLabel = impact.messageCount == 1 ? "1 message" : "\(impact.messageCount) messages"
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: emphasized ? "exclamationmark.triangle.fill" : "arrow.triangle.2.circlepath")
                        .font(Theme.Glyph.smallButton)
                        .foregroundStyle(emphasized ? Theme.tint(.amber) : Theme.secondary)
                        .padding(.top, 2)
                    Text(emphasized
                        ? "The new brain re-reads \(place) on its next reply: ~\(approx) tokens, \(turnsLabel), at full price."
                        : "Another brain would re-read \(place) on its next reply: ~\(approx) tokens, \(turnsLabel), at full price."
                    )
                    .font(Theme.rowDetail)
                    .foregroundStyle(emphasized ? Theme.text : Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                if impact.canCompact, let onCompact {
                    Button("Compact First", action: onCompact)
                        .buttonStyle(TextLinkStyle(color: Theme.secondary))
                        .padding(.leading, 20)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                emphasized ? Theme.tint(.amber).opacity(0.11) : Theme.raised,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(emphasized ? Theme.tint(.amber).opacity(0.32) : Theme.hairline, lineWidth: 1)
            )
        }
    }
}

/// What switching brains costs, as a few quiet words beside the Brain heading. The whole story and
/// Compact open in a popover, so the group under it never grows or moves.
struct BrainSwitchTip: View {
    @Environment(AppModel.self) private var model
    let agentID: UUID
    /// In amber once the person has picked another brain.
    var emphasized = false
    @State private var impact: BrainSwitchImpact?
    @State private var shows = false
    @State private var hovering = false

    var body: some View {
        // A stack rather than a Group: the measuring below has to start while there is nothing to show.
        HStack(spacing: 0) {
            if let impact, impact.isSignificant {
                let approx = UsageSettings.short(impact.tokens)
                Button { shows = true } label: {
                    HStack(spacing: 4) {
                        Text("~\(approx) tokens to switch")
                            .font(Theme.caption)
                            .lineLimit(1)
                        Image(systemName: "info.circle").font(Theme.Glyph.info)
                    }
                    .foregroundStyle(emphasized ? Theme.tint(.amber) : hovering ? Theme.text : Theme.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
                .onHover { hovering = $0 }
                .animation(Theme.quick, value: hovering)
                .clickable()
                .help("What switching brains costs")
                .popover(isPresented: $shows, arrowEdge: .bottom) { explanation(impact, approx: approx) }
            }
        }
        // Measuring reads the whole conversation: once per message, not with every redraw.
        .task(id: "\(agentID)-\(model.messages(for: agentID).count)") {
            impact = model.brainSwitchImpact(for: agentID)
        }
    }

    private func explanation(_ impact: BrainSwitchImpact, approx: String) -> some View {
        let count = impact.messageCount == 1 ? "1 message" : "\(impact.messageCount) messages"
        return VStack(alignment: .leading, spacing: 8) {
            Text("Switching brains")
                .font(Theme.rowTitle)
                .foregroundStyle(Theme.text)
            Text("Another brain starts without this \(impact.isRoom ? "room" : "conversation")'s prompt cache, so its next reply re-reads about \(approx) tokens (\(count)) at full price.")
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if impact.canCompact, !impact.isRoom {
                Text("Compacting first makes that smaller, and spends no tokens.")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Compact Now") {
                    model.compactNow(agentID)
                    shows = false
                }
                .buttonStyle(SecondaryButtonStyle())
            }
        }
        .padding(14)
        .frame(width: Theme.tipWidth, alignment: .leading)
    }
}
