import AppKit
import MusterCore
import SwiftUI

/// A reply drawn as blocks: paragraphs with inline marks, headings, lists, task lists, quotes,
/// tables, and code with its language, colors and copy/wrap controls. `inline` turns a paragraph
/// into styled text, so rooms can bold their @mentions. `style` names what `inline` depends on
/// (who can be mentioned), so a renamed teammate restyles blocks that are otherwise unchanged.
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
        VStack(alignment: .leading, spacing: 10) {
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
        view(for: block)
    }

    @ViewBuilder
    private func view(for block: RichBlock) -> some View {
        switch block {
        case let .paragraph(text):
            MentionText(inline(text))
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
        case let .heading(level, text):
            MentionText(inline(text))
                .font(level <= 1 ? Theme.heading1 : level == 2 ? Theme.heading2 : Theme.bodyEmphasis)
                .foregroundStyle(Theme.text)
                .padding(.top, 2)
        case let .bullets(items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Circle()
                            .fill(Theme.secondary)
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
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: item.done ? "checkmark.square.fill" : "square")
                            .font(Theme.Glyph.taskCheck)
                            .foregroundStyle(item.done ? Theme.tint(.sage) : Theme.tertiary)
                        MentionText(inline(item.text))
                            .foregroundStyle(item.done ? Theme.secondary : Theme.text)
                            .strikethrough(item.done, color: Theme.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.leading, 2)
        case let .numbered(start, items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { offset, item in
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text("\(start + offset).")
                            .monospacedDigit()
                            .foregroundStyle(Theme.secondary)
                            .frame(minWidth: 16, alignment: .trailing)
                        MentionText(inline(item))
                            .foregroundStyle(Theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        case let .quote(text):
            QuoteBlock(text: text, inline: inline)
        case let .code(language, text):
            if language?.lowercased() == "html" {
                HTMLBlock(code: text)
            } else {
                CodeBlock(language: language, code: text)
            }
        case let .table(header, rows):
            TableBlock(header: header, rows: rows, inline: inline)
        case .rule:
            Rectangle().fill(Theme.hairlineStrong).frame(height: 1).padding(.vertical, 2)
        }
    }
}

/// A blockquote, upgraded cleanly when it starts with a GitHub-style callout marker
/// (`[!NOTE]`, `[!TIP]`, `[!IMPORTANT]`, `[!WARNING]`, `[!CAUTION]`).
private struct QuoteBlock: View {
    let text: String
    let inline: @MainActor (String) -> AttributedString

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
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(callout.tint)
                    .frame(width: 3)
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
            .background(callout.tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Theme.codeBackground.opacity(0.55), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }
}

/// Code in a quiet panel: its language, wrap toggle, and a copy button on top, colored by token,
/// with optional non-selectable line numbers on multi-line blocks.
struct CodeBlock: View {
    let language: String?
    let code: String
    @State private var copied = false
    @State private var wrap = false

    private var lineCount: Int {
        code.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
    }

    private var highlighted: AttributedString {
        RenderCache.code(code, language: language) {
            var string = AttributedString(code)
            string.foregroundColor = Theme.code(.plain)
            for span in CodeToken.spans(in: code, language: language) {
                guard let lower = AttributedString.Index(span.range.lowerBound, within: string),
                      let upper = AttributedString.Index(span.range.upperBound, within: string)
                else { continue }
                string[lower..<upper].foregroundColor = Theme.code(span.token)
            }
            return string
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(language ?? "code")
                    .font(Theme.codeHeader)
                    .foregroundStyle(Theme.tertiary)
                if lineCount > 1 {
                    Text("· \(lineCount) lines")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.tertiary.opacity(0.75))
                        .monospacedDigit()
                }
                Spacer()
                Button { wrap.toggle() } label: {
                    Label(wrap ? "Scroll" : "Wrap", systemImage: wrap ? "arrow.left.and.right" : "text.alignleft")
                        .font(Theme.codeHeader)
                        .foregroundStyle(wrap ? Theme.text : Theme.secondary)
                }
                .buttonStyle(PressableStyle())
                .help(wrap ? "Scroll long lines horizontally" : "Wrap long lines")

                Button(action: copy) {
                    // Both labels share one width, so the header never shifts when it flips.
                    ZStack(alignment: .trailing) {
                        Label("Copied", systemImage: "checkmark").opacity(copied ? 1 : 0)
                        Label("Copy", systemImage: "doc.on.doc").opacity(copied ? 0 : 1)
                    }
                    .font(Theme.codeHeader)
                    .foregroundStyle(copied ? Theme.tint(.sage) : Theme.secondary)
                }
                .buttonStyle(PressableStyle())
                .help("Copy the code")
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.codeBorder).frame(height: 1) }

            if wrap {
                Text(highlighted)
                    .font(Theme.codeFont)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            } else {
                HStack(alignment: .top, spacing: 0) {
                    if lineCount >= 4 {
                        // Separate non-selectable gutter so dragging across code copies only code.
                        Text((1...lineCount).map(String.init).joined(separator: "\n"))
                            .font(Theme.codeFont)
                            .lineSpacing(3)
                            .monospacedDigit()
                            .foregroundStyle(Theme.tertiary.opacity(0.6))
                            .multilineTextAlignment(.trailing)
                            .padding(.vertical, 12)
                            .padding(.leading, 10)
                            .padding(.trailing, 8)
                            .overlay(alignment: .trailing) {
                                Rectangle().fill(Theme.codeBorder).frame(width: 1)
                            }
                            .accessibilityHidden(true)
                    }
                    ScrollView(.horizontal) {
                        Text(highlighted)
                            .font(Theme.codeFont)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: true, vertical: true)
                            .padding(12)
                    }
                    .scrollIndicators(.never)
                }
            }
        }
        .background(Theme.codeBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.codeBorder, lineWidth: 1)
        }
        .animation(Theme.quick, value: copied)
        .animation(Theme.quick, value: wrap)
        .settles($copied, to: false, after: 1.6)
    }

    private func copy() {
        Pasteboard.copy(code)
        copied = true
    }
}

/// A framed, horizontally scrollable table: tinted header, hairlines between rows, numbers right-aligned.
private struct TableBlock: View {
    let header: [String]
    let rows: [[String]]
    let inline: @MainActor (String) -> AttributedString

    private func isNumeric(_ column: Int) -> Bool {
        let values = rows.map { $0[column] }.filter { !$0.isEmpty }
        return !values.isEmpty && values.allSatisfy { value in
            value.contains(where: \.isNumber) && value.allSatisfy { $0.isNumber || " .,€$%£-+".contains($0) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal) {
                grid
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
            .scrollIndicators(.never)
            .background(Theme.codeBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.codeBorder, lineWidth: 1)
            }
            TableCopyButtons(header: header, rows: rows)
        }
    }

    private var grid: some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
            GridRow {
                ForEach(header.indices, id: \.self) { column in
                    Text(inline(header[column]))
                        .font(Theme.tableHeader)
                        .foregroundStyle(Theme.secondary)
                        .gridColumnAlignment(isNumeric(column) ? .trailing : .leading)
                }
            }
            Rectangle()
                .fill(Theme.hairlineStrong)
                .frame(height: 1)
                .gridCellUnsizedAxes(.horizontal)
            ForEach(rows.indices, id: \.self) { row in
                if row > 0 {
                    Rectangle()
                        .fill(Theme.hairline)
                        .frame(height: 1)
                        .gridCellUnsizedAxes(.horizontal)
                }
                GridRow {
                    ForEach(header.indices, id: \.self) { column in
                        Text(inline(rows[row][column]))
                            .foregroundStyle(Theme.text)
                            .monospacedDigit()
                    }
                }
            }
        }
    }
}

/// Under a table: copy it as Markdown or CSV. Each says Copied for a moment, in its own width.
struct TableCopyButtons: View {
    let header: [String]
    let rows: [[String]]
    @State private var copied: String?

    var body: some View {
        HStack(spacing: 14) {
            Spacer(minLength: 0)
            button("Markdown") { TableExport.markdown(header: header, rows: rows) }
            button("CSV") { TableExport.csv(header: header, rows: rows) }
        }
        .font(Theme.smallButton)
        .foregroundStyle(Theme.tertiary)
        .animation(Theme.quick, value: copied)
        .settles($copied, to: nil, after: 1.4)
    }

    private func button(_ format: String, _ text: @escaping () -> String) -> some View {
        Button {
            Pasteboard.copy(text())
            copied = format
        } label: {
            ZStack(alignment: .leading) {
                Label("Copied", systemImage: "checkmark").opacity(copied == format ? 1 : 0)
                Label("Copy as \(format)", systemImage: "doc.on.doc").opacity(copied == format ? 0 : 1)
            }
        }
        .buttonStyle(PressableStyle())
        .help("Copy the table as \(format)")
    }
}

/// Parsed replies, kept so a chat that redraws while a reply streams in parses each finished
/// Bounded `NSCache`-backed caches for parsed Markdown blocks, styled inline paragraphs, and
/// syntax-highlighted code blocks. Using `NSCache` prevents thrashing (wiping the entire cache)
/// when switching back and forth between busy teammates like CTO and CMO.
@MainActor
enum RenderCache {
    private final class Box<T> {
        let value: T
        init(_ value: T) { self.value = value }
    }

    private static let parsed: NSCache<NSString, Box<[RichBlock]>> = {
        let cache = NSCache<NSString, Box<[RichBlock]>>()
        cache.countLimit = 1_500
        return cache
    }()

    private static let styled: NSCache<NSString, Box<AttributedString>> = {
        let cache = NSCache<NSString, Box<AttributedString>>()
        cache.countLimit = 4_000
        return cache
    }()

    private static let highlightedCode: NSCache<NSString, Box<AttributedString>> = {
        let cache = NSCache<NSString, Box<AttributedString>>()
        cache.countLimit = 1_000
        return cache
    }()

    static func blocks(_ text: String) -> [RichBlock] {
        let key = text as NSString
        if let hit = parsed.object(forKey: key) { return hit.value }
        let blocks = RichBlock.parse(text)
        parsed.setObject(Box(blocks), forKey: key)
        return blocks
    }

    /// `key` tells apart the same text styled differently (which names are mentions).
    static func inline(_ text: String, key: String, _ make: () -> AttributedString) -> AttributedString {
        let cacheKey = (key + "\u{0}" + text) as NSString
        if let hit = styled.object(forKey: cacheKey) { return hit.value }
        let string = make()
        styled.setObject(Box(string), forKey: cacheKey)
        return string
    }

    static func code(_ text: String, language: String?, _ make: () -> AttributedString) -> AttributedString {
        let cacheKey = ((language ?? "") + "\u{0}" + text) as NSString
        if let hit = highlightedCode.object(forKey: cacheKey) { return hit.value }
        let string = make()
        highlightedCode.setObject(Box(string), forKey: cacheKey)
        return string
    }
}
