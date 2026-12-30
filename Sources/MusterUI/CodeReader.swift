import AppKit
import MusterCore
import SwiftUI

/// A read-only native text view gives long logs continuous selection and macOS Find.
struct CodeReader: View {
    let title: String
    let language: String?
    let source: String
    @Environment(\.dismiss) private var dismiss
    @State private var wrap = true
    @State private var size = 3
    @State private var copied = false
    @State private var findRequest = 0

    var body: some View {
        VStack(spacing: 0) {
            RenderBar(title: title, icon: "text.alignleft", detail: "\(RichBlock.lineCount(of: source)) lines", sheet: true) {
                RenderAction(title: "Find", icon: "magnifyingglass") { findRequest += 1 }
                    .keyboardShortcut("f", modifiers: .command)
                RenderAction(title: "Wrap lines", icon: "return", active: wrap) { wrap.toggle() }
                Divider().frame(height: Theme.Render.action)
                RenderAction(title: "Smaller text", icon: "minus") { size -= 1 }
                    .keyboardShortcut("-", modifiers: .command)
                    .disabled(size == 0)
                RenderAction(title: "\(Int(Theme.Render.readerSizes[size])) pt", icon: "textformat", showTitle: true) { size = 3 }
                    .keyboardShortcut("0", modifiers: .command)
                    .help("Reset text size")
                RenderAction(title: "Larger text", icon: "plus") { size += 1 }
                    .keyboardShortcut("=", modifiers: .command)
                    .disabled(size == Theme.Render.readerSizes.count - 1)
                Divider().frame(height: Theme.Render.action)
                RenderAction(title: "Copy all", icon: "doc.on.doc", confirmed: copied) {
                    Pasteboard.copy(source)
                    copied = true
                }
                Button("Done") { dismiss() }.buttonStyle(SecondaryButtonStyle()).keyboardShortcut(.cancelAction)
            }
            SourceText(source: source, language: language, wrap: wrap,
                       size: Theme.Render.readerSizes[size], findRequest: findRequest)
        }
        .frame(width: Theme.Render.readerWidth, height: Theme.Render.readerHeight)
        .sheetSurface()
        .settles($copied, to: false, after: 1.6)
    }
}

struct SourceText: NSViewRepresentable {
    let source: String
    let language: String?
    let wrap: Bool
    let size: CGFloat
    let findRequest: Int

    final class Coordinator {
        var source: String?
        var language: String?
        var size: CGFloat?
        var wrap: Bool?
        var findRequest = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let text = scroll.documentView as? NSTextView else { return scroll }
        text.isEditable = false
        text.isSelectable = true
        text.usesFindBar = true
        text.isIncrementalSearchingEnabled = true
        text.isAutomaticLinkDetectionEnabled = false
        text.drawsBackground = false
        text.textContainerInset = NSSize(width: Theme.Render.inset, height: Theme.Render.inset)
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? NSTextView else { return }
        let state = context.coordinator
        if state.wrap != wrap {
            scroll.hasHorizontalScroller = !wrap
            text.isHorizontallyResizable = !wrap
            text.autoresizingMask = wrap ? [.width] : []
            text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            text.textContainer?.widthTracksTextView = wrap
            if wrap {
                text.setFrameSize(NSSize(width: scroll.contentSize.width, height: text.frame.height))
            } else {
                text.textContainer?.containerSize = text.maxSize
            }
            state.wrap = wrap
        }
        if state.source != source || state.language != language {
            text.textStorage?.setAttributedString(Self.styled(source, language: language))
            state.source = source
            state.language = language
            state.size = nil
        }
        if state.size != size {
            text.font = .monospacedSystemFont(ofSize: size, weight: .regular)
            state.size = size
        }
        if state.findRequest != findRequest {
            state.findRequest = findRequest
            let item = NSMenuItem()
            item.tag = NSTextFinder.Action.showFindInterface.rawValue
            text.performFindPanelAction(item)
        }
    }

    static func styled(_ source: String, language: String?) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = Theme.Render.codeLeading
        let result = NSMutableAttributedString(string: source, attributes: [
            .foregroundColor: NSColor(Theme.text), .paragraphStyle: paragraph
        ])
        guard let language else { return result }
        for span in CodeToken.spans(in: source, language: language) {
            let range = NSRange(span.range, in: source)
            let color = NSColor(Theme.code(span.token))
            result.addAttribute(.foregroundColor, value: color, range: range)
            if span.token == .added || span.token == .removed {
                result.addAttribute(.backgroundColor, value: color.withAlphaComponent(0.1), range: range)
            }
        }
        return result
    }
}
