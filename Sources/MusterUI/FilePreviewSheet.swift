import AppKit
import MusterCore
import PDFKit
import QuickLookUI
import SwiftUI
import UniformTypeIdentifiers

/// The file a message pointed at, shown over the chat: its words when they can be read, and a
/// way to open it in its own app.
struct FilePreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let file: PreviewedFile
    @State private var text: String?
    @State private var problem: String?
    /// A file to look at rather than read, and what shows it.
    @State private var look: Look?

    private enum Look { case media(RichBlock.MediaKind), pdf, quickLook }
    @State private var markdownMode: MarkdownPreviewMode = .rendered

    private enum MarkdownPreviewMode: String, CaseIterable {
        case rendered = "Rendered"
        case raw = "Raw"
    }

    private var isCode: Bool {
        [
            "swift", "ts", "tsx", "js", "jsx", "mjs", "c", "h", "cpp", "cc", "rs", "go",
            "py", "rb", "sh", "zsh", "bash", "sql", "json", "yaml", "yml", "toml", "xml",
            "html", "css", "scss", "java", "kt", "md",
        ].contains(file.url.pathExtension.lowercased())
    }

    private var isMarkdown: Bool {
        ["md", "markdown", "mdown", "markdn"].contains(file.url.pathExtension.lowercased())
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: FileCard.symbol(for: file.url))
                    .font(Theme.Glyph.dataCard)
                    .foregroundStyle(Theme.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(file.url.lastPathComponent)
                        .font(Theme.bodyEmphasis)
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Text(file.url.deletingLastPathComponent().path)
                        .font(Theme.meta)
                        .foregroundStyle(Theme.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 12)
                if isMarkdown {
                    Picker("Markdown view", selection: $markdownMode) {
                        ForEach(MarkdownPreviewMode.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityLabel("Markdown view")
                }
                let editors = look != nil ? [] : ExternalEditor.installed
                if editors.count == 1, let editor = editors.first {
                    Button("Open in \(editor.name)") { editor.open(file.url) }
                        .buttonStyle(SecondaryButtonStyle())
                } else if editors.count > 1 {
                    Menu("Open in…") {
                        ForEach(editors) { editor in
                            Button(editor.name) { editor.open(file.url) }
                        }
                        Divider()
                        Button("Default App") { NSWorkspace.shared.open(file.url) }
                    }
                    .menuStyle(.button)
                    .buttonStyle(SecondaryButtonStyle())
                    .fixedSize()
                } else {
                    Button("Open") { NSWorkspace.shared.open(file.url) }
                        .buttonStyle(SecondaryButtonStyle())
                }
                Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
                    .buttonStyle(SecondaryButtonStyle())
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(Theme.Glyph.dismiss)
                        .foregroundStyle(Theme.secondary)
                }
                .buttonStyle(PressableStyle())
                .keyboardShortcut(.cancelAction)
                .help("Close")
                .accessibilityLabel("Close")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            Rectangle().fill(Theme.hairline).frame(height: 1)
            preview
        }
        .frame(minWidth: Theme.previewWidth, minHeight: Theme.previewHeight)
        .background(Theme.canvas)
        .task(id: file.url) { await load() }
    }

    @ViewBuilder
    private var preview: some View {
        if let look {
            switch look {
            case let .media(kind):
                MediaRenderCard(kind: kind, alt: file.url.lastPathComponent, rawURL: file.url.absoluteString)
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .pdf: PDFPages(url: file.url)
            case .quickLook: QuickLook(url: file.url)
            }
        } else if let text, !text.isEmpty {
            ScrollView {
                if isMarkdown && markdownMode == .rendered {
                    RichTextView(text: text, style: "file-preview")
                        // Its pictures are beside it.
                        .environment(\.localFileRoot, file.url.deletingLastPathComponent())
                        .textSelection(.enabled)
                        .frame(maxWidth: Theme.readingWidth, alignment: .leading)
                        .padding(20)
                        .frame(maxWidth: .infinity, alignment: .center)
                } else if isCode {
                    FileCodePreview(code: text, language: file.url.pathExtension.lowercased())
                } else {
                    Text(text)
                        .font(Theme.codeFont)
                        .foregroundStyle(Theme.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } else if let problem {
            VStack(spacing: 10) {
                Image(systemName: "doc.questionmark")
                    .font(Theme.Glyph.meta)
                    .foregroundStyle(Theme.tertiary)
                Text(problem)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func load() async {
        text = nil
        problem = nil
        let url = file.url
        look = Self.look(for: url)
        guard look == nil else { return }
        let outcome: Result<String, PreviewReadError> = await Task.detached(priority: .userInitiated) {
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
            guard size <= 512_000 else {
                return .failure(.tooLarge)
            }
            guard let data = try? Data(contentsOf: url) else {
                return .failure(.unreadable)
            }
            guard let decoded = String(data: data, encoding: .utf8) else {
                return .failure(.binary)
            }
            guard !decoded.isEmpty else {
                return .failure(.empty)
            }
            return .success(decoded)
        }.value
        guard !Task.isCancelled else { return }
        switch outcome {
        case .success(let decoded):
            text = decoded
        case .failure(.binary):
            look = .quickLook
        case .failure(let error):
            problem = error.message
        }
    }

    private static func look(for url: URL) -> Look? {
        // `.ts` is a video stream to macOS and TypeScript to everyone here.
        guard let type = UTType(filenameExtension: url.pathExtension), url.pathExtension.lowercased() != "ts" else { return nil }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .image) { return .media(.image) }
        if type.conforms(to: .audiovisualContent) { return .media(.video) }
        return nil
    }

    private enum PreviewReadError: Error {
        case tooLarge, unreadable, binary, empty

        var message: String {
            switch self {
            case .tooLarge: "This file is too large to preview here. Open it instead."
            case .unreadable: "Muster could not read this file."
            case .binary: "This file is not text, so there is nothing to show here. Open it instead."
            case .empty: "This file is empty."
            }
        }
    }
}

private struct PDFPages: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = PDFDocument(url: url)
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        if view.document?.documentURL != url { view.document = PDFDocument(url: url) }
    }
}

/// Any other file, as Finder shows it.
private struct QuickLook: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal) ?? QLPreviewView()
        view.autostarts = false
        view.shouldCloseWithWindow = false
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if view.previewItem?.previewItemURL != url { view.previewItem = url as NSURL }
    }

    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) { view.close() }
}

/// Source files use the same token palette as code in replies, with a fixed line number gutter.
/// Tokenization and line numbering run once at init rather than on every scroll or resize redraw.
private struct FileCodePreview: View {
    let highlighted: AttributedString
    let lineNumbers: String

    init(code: String, language: String) {
        var result = AttributedString(code)
        result.foregroundColor = Theme.code(.plain)
        for span in CodeToken.spans(in: code, language: language) {
            guard let lower = AttributedString.Index(span.range.lowerBound, within: result),
                  let upper = AttributedString.Index(span.range.upperBound, within: result)
            else { continue }
            result[lower..<upper].foregroundColor = Theme.code(span.token)
        }
        self.highlighted = result
        self.lineNumbers = (1...max(1, code.components(separatedBy: "\n").count))
            .map(String.init)
            .joined(separator: "\n")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Text(lineNumbers)
                .font(Theme.codeFont)
                .lineSpacing(3)
                .foregroundStyle(Theme.tertiary)
                .multilineTextAlignment(.trailing)
                .frame(minWidth: 46, alignment: .trailing)
                .padding(.leading, 12)
                .padding(.trailing, 12)
                .textSelection(.disabled)
            Rectangle()
                .fill(Theme.codeBorder)
                .frame(width: 1)
            ScrollView(.horizontal) {
                Text(highlighted)
                    .font(Theme.codeFont)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(.leading, 12)
                    .padding(.trailing, 20)
            }
            .scrollIndicators(.automatic)
        }
        .padding(.vertical, 14)
        .background(Theme.codeBackground)
    }
}
