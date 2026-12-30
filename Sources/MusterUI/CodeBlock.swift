import MusterCore
import SwiftUI

/// Code in a refined panel: language icon & label, diff stats when showing a diff, wrap toggle,
/// copy button, single-Text attributed diff highlighting, collapsible long blocks, and cached
/// non-selectable line numbers.
struct CodeBlock: View, Equatable {
    static let collapseThreshold = 28
    static let collapsedLines = 22

    let language: String?
    let code: String
    var title: String? = nil
    @State private var copied = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var focus = false
    @State private var wrap = false
    @State private var expanded = false

    nonisolated static func == (lhs: CodeBlock, rhs: CodeBlock) -> Bool {
        lhs.language == rhs.language && lhs.code == rhs.code && lhs.title == rhs.title
    }

    private var normalizedLanguage: String {
        (language ?? "").lowercased()
    }

    private var isDiff: Bool {
        normalizedLanguage == "diff" || normalizedLanguage == "patch"
    }

    private var languageSymbol: String {
        switch normalizedLanguage {
        case "diff", "patch": "plus.forwardslash.minus"
        case "bash", "sh", "zsh", "shell": "terminal"
        case "json", "jsonc", "yaml", "yml", "toml": "curlybraces"
        case "sql": "cylinder"
        case "swift": "swift"
        case "markdown", "md": "doc.richtext"
        default: "chevron.left.forwardslash.chevron.right"
        }
    }

    var body: some View {
        let totalLines = RichBlock.lineCount(of: code)
        let previewLines = isDiff ? 10 : Self.collapsedLines
        let isLong = totalLines > (isDiff ? previewLines : Self.collapseThreshold)
        let shownCode = (isLong && !expanded) ? RichBlock.firstLines(of: code, limit: previewLines) : code
        let shownLines = (isLong && !expanded) ? previewLines : totalLines
        let stats = isDiff ? RichBlock.diffStats(in: code) : (added: 0, removed: 0)
        let rendered = highlighted(shownCode)

        VStack(alignment: .leading, spacing: 0) {
            RenderBar(title: heading, icon: languageSymbol, detail: isDiff ? "" : (totalLines == 1 ? "1 line" : "\(totalLines) lines")) {
                if isDiff, stats.added + stats.removed > 0 {
                    Text("+\(stats.added)").foregroundStyle(Theme.added)
                    Text("−\(stats.removed)").foregroundStyle(Theme.removed).padding(.trailing, 6)
                }
                RenderAction(title: "Wrap lines", icon: "arrow.turn.down.left", active: wrap, action: toggleWrap)
                RenderAction(title: "Expand code", icon: "arrow.up.left.and.arrow.down.right") { focus = true }
                RenderAction(title: "Copy Code", icon: "doc.on.doc", confirmed: copied, action: copy)
            }

            if wrap {
                Text(rendered)
                    .font(Theme.codeFont)
                    .lineSpacing(Theme.Render.codeLeading)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            } else {
                HStack(alignment: .top, spacing: 0) {
                    if !isDiff, shownLines >= 4 {
                        // Separate non-selectable gutter so dragging across code copies only code.
                        Text(RenderCache.lineNumbers(count: shownLines))
                            .font(Theme.codeFont)
                            .lineSpacing(Theme.Render.codeLeading)
                            .monospacedDigit()
                            .foregroundStyle(Theme.Render.gutter)
                            .multilineTextAlignment(.trailing)
                            .padding(.vertical, 12)
                            .padding(.leading, 10)
                            .padding(.trailing, 8)
                            .overlay(alignment: .trailing) {
                                Rectangle().fill(Theme.codeBorder).frame(width: 1)
                            }
                            .textSelection(.disabled)
                            .accessibilityHidden(true)
                    }
                    ScrollView(.horizontal) {
                        Text(rendered)
                            .font(Theme.codeFont)
                            .lineSpacing(Theme.Render.codeLeading)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: true, vertical: true)
                            .background { if isDiff { DiffBands(code: shownCode) } }
                            .padding(12)
                    }
                    .scrollIndicators(.automatic)
                }
            }

            if isLong {
                Button(action: toggleExpand) {
                    HStack(spacing: 5) {
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(Theme.Glyph.chevron)
                        Text(expanded ? "Show less" : "Show all \(totalLines) lines")
                            .font(Theme.smallButton)
                            .monospacedDigit()
                    }
                    .foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 28)
                    .background(Theme.Render.toolbar)
                    .overlay(alignment: .top) { Divider() }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle()).clickable()
            }
        }
        .renderPanel()
        .animation(reduceMotion ? nil : Theme.Render.transition, value: expanded)
        .animation(reduceMotion ? nil : Theme.settle, value: wrap)
        .settles($copied, to: false, after: 1.6)
        .sheet(isPresented: $focus) {
            CodeReader(title: heading, language: language, source: code)
        }
    }

    private var heading: String {
        if let title { return title }
        switch normalizedLanguage {
        case "": return "Code"
        case "js", "javascript": return "JavaScript"
        case "ts", "typescript": return "TypeScript"
        case "json", "sql", "yaml", "css": return normalizedLanguage.uppercased()
        case "sh", "shell": return "Shell"
        default: return normalizedLanguage.prefix(1).uppercased() + normalizedLanguage.dropFirst()
        }
    }

    private func highlighted(_ source: String) -> AttributedString {
        if isDiff { return RenderCache.diff(source, washed: wrap) }
        return RenderCache.code(source, language: language) {
            var string = AttributedString(source)
            string.foregroundColor = Theme.code(.plain)
            for span in CodeToken.spans(in: source, language: language) {
                guard let lower = AttributedString.Index(span.range.lowerBound, within: string),
                      let upper = AttributedString.Index(span.range.upperBound, within: string)
                else { continue }
                string[lower..<upper].foregroundColor = Theme.code(span.token)
            }
            return string
        }
    }

    private func toggleWrap() { wrap.toggle() }
    private func toggleExpand() { expanded.toggle() }
    private func copy() {
        Pasteboard.copy(code)
        copied = true
    }
}

/// The color behind the changed lines of a diff, edge to edge. Unwrapped lines are all as tall, so
/// their places come from the text's height and the text stays one selectable piece.
private struct DiffBands: View {
    let code: String

    var body: some View {
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
        ZStack {
            Bands(lines: lines.map { $0.hasPrefix("+") && !$0.hasPrefix("+++") }).fill(Theme.added.opacity(Theme.Render.diffWash))
            Bands(lines: lines.map { $0.hasPrefix("-") && !$0.hasPrefix("---") }).fill(Theme.removed.opacity(Theme.Render.diffWash))
            Bands(lines: lines.map { $0.hasPrefix("@@") }).fill(Theme.tint(.sky).opacity(Theme.Render.diffWash))
        }
        // Past both edges of the panel, whatever the text's width: the scroll view clips it.
        .padding(.horizontal, -Theme.Render.readerWidth * 2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct Bands: Shape {
        let lines: [Bool]

        func path(in rect: CGRect) -> Path {
            let leading = Theme.Render.codeLeading
            let step = (rect.height + leading) / CGFloat(max(lines.count, 1))
            var path = Path()
            for (index, marked) in lines.enumerated() where marked {
                path.addRect(CGRect(x: rect.minX, y: rect.minY + CGFloat(index) * step - leading / 2, width: rect.width, height: step))
            }
            return path
        }
    }
}
