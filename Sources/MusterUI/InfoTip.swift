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
                        ? "Changing brains drops prompt cache — this teammate will re-read ~\(approx) tokens (\(turnsLabel) in \(place)) uncached on its next reply."
                        : "Switching brains drops prompt cache — the new model re-reads ~\(approx) tokens (\(turnsLabel) in \(place)) uncached on its next reply."
                    )
                    .font(Theme.rowDetail)
                    .foregroundStyle(emphasized ? Theme.text : Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                if impact.canCompact, let onCompact {
                    Button("Compact first (0 tokens)", action: onCompact)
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
