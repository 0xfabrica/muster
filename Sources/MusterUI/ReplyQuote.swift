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
    let onClose: () -> Void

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
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .font(Theme.Glyph.replying)
                    Text(quote.author == "you" ? "Replying to yourself" : "Replying to \(quote.author)")
                        .font(Theme.replyHeading)
                }
                .foregroundStyle(tint)
                Text(quote.text.replacingOccurrences(of: "\n", with: " "))
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(Theme.Glyph.dismiss)
                    .foregroundStyle(Theme.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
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
