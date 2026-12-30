import AppKit
import MusterCore
import SwiftUI

/// A reply drawn as blocks: paragraphs with inline marks, headings, lists, task lists, quotes,
/// tables, media render cards, HTML/SVG previews, and syntax-colored code/diffs. `inline` turns a
/// paragraph into styled text, so rooms can bold their @mentions. `style` names what `inline`
/// depends on (who can be mentioned), so a renamed teammate restyles blocks that are otherwise
/// unchanged.
struct RichTextView: View, Equatable {
    let text: String
    var style = ""
    var inline: @MainActor (String) -> AttributedString = { MessageBubble.markdown($0) }

    /// `inline` is made anew with every redraw of the bubble around it, but what it does is named
    /// by `style`: without this, the pointer passing over a reply while scrolling drew it again.
    nonisolated static func == (lhs: RichTextView, rhs: RichTextView) -> Bool {
        lhs.text == rhs.text && lhs.style == rhs.style
    }

    var body: some View {
        let blocks = RenderCache.blocks(text)
        VStack(alignment: .leading, spacing: Theme.Prose.block) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                BlockView(block: block, style: style, inline: inline)
                    .equatable()
            }
        }
    }
}

/// One block of a reply. Equal blocks skip their body, so while a reply streams in only its
/// last block, the one still growing, is drawn again.
private struct BlockView: View, Equatable {
    let block: RichBlock
    let style: String
    let inline: @MainActor (String) -> AttributedString

    nonisolated static func == (lhs: BlockView, rhs: BlockView) -> Bool {
        lhs.block == rhs.block && lhs.style == rhs.style
    }

    var body: some View {
        switch block {
        case let .paragraph(text):
            MentionText(inline(text))
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
        case let .heading(level, text):
            VStack(alignment: .leading, spacing: 5) {
                MentionText(inline(text))
                    .font(level <= 1 ? Theme.heading1 : level == 2 ? Theme.heading2 : Theme.bodyEmphasis)
                    .foregroundStyle(Theme.text)
                if level <= 1 {
                    Rectangle()
                        .fill(Theme.hairline)
                        .frame(height: 1)
                }
            }
            .padding(.top, level <= 2 ? Theme.Prose.heading : 4)
        case let .bullets(items):
            VStack(alignment: .leading, spacing: Theme.Prose.item) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Circle()
                            .fill(Theme.secondary.opacity(0.85))
                            .frame(width: 4.5, height: 4.5)
                            .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }
                        MentionText(inline(item))
                            .foregroundStyle(Theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.leading, 2)
        case let .tasks(items):
            VStack(alignment: .leading, spacing: Theme.Prose.item) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                            .font(Theme.Glyph.taskCheck)
                            .foregroundStyle(item.done ? Theme.tint(.sage) : Theme.tertiary)
                        MentionText(inline(item.text))
                            .foregroundStyle(item.done ? Theme.secondary : Theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.leading, 2)
        case let .numbered(start, items):
            VStack(alignment: .leading, spacing: Theme.Prose.item) {
                ForEach(Array(items.enumerated()), id: \.offset) { offset, item in
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text("\(start + offset).")
                            .font(Theme.control)
                            .monospacedDigit()
                            .foregroundStyle(Theme.secondary)
                            .frame(minWidth: 18, alignment: .trailing)
                        MentionText(inline(item))
                            .foregroundStyle(Theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        case let .quote(text):
            QuoteBlock(text: text, style: style, inline: inline).equatable()
        case let .code(language, text):
            switch language?.lowercased() {
            case "html":
                HTMLBlock(code: text).equatable()
            case "svg":
                HTMLBlock(code: text, title: "SVG", wrapAsSVG: true).equatable()
            default:
                CodeBlock(language: language, code: text).equatable()
            }
        case let .table(header, rows):
            TableBlock(header: header, rows: rows, style: style, inline: inline).equatable()
        case let .media(kind, alt, url):
            MediaRenderCard(kind: kind, alt: alt, rawURL: url).equatable().id(url)
        case .rule:
            Rectangle().fill(Theme.hairlineStrong).frame(height: 1).padding(.vertical, 4)
        }
    }
}

/// A blockquote, upgraded cleanly when it starts with a GitHub-style callout marker
/// (`[!NOTE]`, `[!TIP]`, `[!IMPORTANT]`, `[!WARNING]`, `[!CAUTION]`).
private struct QuoteBlock: View, Equatable {
    let text: String
    let style: String
    let inline: @MainActor (String) -> AttributedString

    nonisolated static func == (lhs: QuoteBlock, rhs: QuoteBlock) -> Bool {
        lhs.text == rhs.text && lhs.style == rhs.style
    }

    private struct Callout {
        let title: String
        let symbol: String
        let tint: Color
        let body: String
    }

    private var callout: Callout? {
        let lines = text.components(separatedBy: "\n")
        guard let first = lines.first?.trimmingCharacters(in: .whitespaces).uppercased() else { return nil }
        let body = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        switch first {
        case "[!NOTE]":
            return Callout(title: "Note", symbol: "info.circle.fill", tint: Theme.tint(.sky), body: body)
        case "[!TIP]":
            return Callout(title: "Tip", symbol: "lightbulb.fill", tint: Theme.tint(.sage), body: body)
        case "[!IMPORTANT]":
            return Callout(title: "Important", symbol: "exclamationmark.circle.fill", tint: Theme.tint(.iris), body: body)
        case "[!WARNING]":
            return Callout(title: "Warning", symbol: "exclamationmark.triangle.fill", tint: Theme.tint(.amber), body: body)
        case "[!CAUTION]":
            return Callout(title: "Caution", symbol: "exclamationmark.octagon.fill", tint: Theme.danger, body: body)
        default:
            return nil
        }
    }

    var body: some View {
        if let callout {
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Image(systemName: callout.symbol)
                            .font(Theme.Glyph.calloutIcon)
                        Text(callout.title)
                            .font(Theme.cardHeader)
                    }
                    .foregroundStyle(callout.tint)
                    if !callout.body.isEmpty {
                        MentionText(inline(callout.body))
                            .foregroundStyle(Theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(callout.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: Theme.Render.radius, style: .continuous))
        } else {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(Theme.hairlineStrong)
                    .frame(width: 3)
                MentionText(inline(text))
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Theme.codeBackground.opacity(0.65), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
    }
}
