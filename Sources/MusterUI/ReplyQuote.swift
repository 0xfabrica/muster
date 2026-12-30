import MusterCore
import SwiftUI

/// Above a reply: one quiet line naming what it answers. Clicking it scrolls there.
struct QuoteLine: View {
    let quote: Quote
    var onTap: (() -> Void)?

    var body: some View {
        Button { onTap?() } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrowshape.turn.up.left")
                    .font(Theme.Glyph.reply)
                Text(quote.author == "you" ? "You" : quote.author)
                    .fontWeight(.medium)
                Text(quote.text.replacingOccurrences(of: "\n", with: " "))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .font(Theme.smallDetail)
            .foregroundStyle(Theme.tertiary)
            .frame(maxWidth: 420, alignment: .trailing)
            .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.quiet)
        .help("Show the message this answers")
    }
}

/// Tucked behind the top of the composer while the person writes a reply.
struct ReplyBanner: View {
    @Environment(AppModel.self) private var model
    let quote: Quote
    let reveal: () -> Void
    let onClose: () -> Void
    @State private var overQuote = false
    @State private var hovering = false

    /// How far the banner runs under the composer, so the two read as one piece.
    static let tuck: CGFloat = 20

    /// The quoted teammate's color, so who you answer reads before the words; quiet for yourself.
    private var tint: Color {
        model.agents.first { $0.name == quote.author }.map { Theme.tint($0.tint) } ?? Theme.secondary
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(tint)
                .frame(width: 3)
                .padding(.vertical, 1)
            Button(action: reveal) {
                HStack(spacing: Theme.Conversation.panelActionGap) {
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .font(Theme.Glyph.replying)
                        .foregroundStyle(tint)
                    Text(quote.author == "you" ? "You" : quote.author)
                        .font(Theme.replyHeading)
                        .foregroundStyle(tint)
                        .lineLimit(1)
                        .layoutPriority(1)
                    Text(verbatim: quote.text.replacingOccurrences(of: "\n", with: " "))
                        .font(Theme.rowDetail)
                        .foregroundStyle(overQuote ? Theme.text : Theme.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .onHover { overQuote = $0 }
            .clickable()
            .help("Show original message")
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(Theme.Glyph.dismiss)
                    .foregroundStyle(Theme.secondary)
                    .frame(width: Theme.Conversation.chipHeight, height: Theme.Conversation.chipHeight)
                    .background(Theme.hover.shown(when: hovering), in: Circle())
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .onHover { hovering = $0 }
            .clickable()
            .keyboardShortcut(.cancelAction)
            .help("Cancel the reply (Esc)")
            .accessibilityLabel("Cancel the reply")
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 14)
        .padding(.top, 9)
        .padding(.bottom, 9 + Self.tuck)
        .background(Theme.raised, in: UnevenRoundedRectangle(topLeadingRadius: 14, topTrailingRadius: 14, style: .continuous))
        .padding(.horizontal, 8)
        .padding(.bottom, -Self.tuck)
    }
}
