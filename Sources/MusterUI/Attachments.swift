import AppKit
import MusterCore
import SwiftUI

/// A picture from the workspace, cropped to a rounded square, or whole inside a box when `fit`
/// is given. Read once, off the main thread.
struct PictureThumbnail: View {
    let url: URL
    var side: CGFloat = 64
    var fit: CGSize?
    @State private var image: NSImage?

    /// The whole picture at its own shape, as large as the box allows.
    private var fitted: CGSize {
        guard let fit, let size = image?.size, size.width > 0, size.height > 0 else { return CGSize(width: side, height: side) }
        let scale = min(fit.width / size.width, fit.height / size.height, 1)
        return CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }

    var body: some View {
        ZStack {
            Theme.raised
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            }
        }
        .frame(width: fitted.width, height: fitted.height)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
        .task(id: url) {
            let url = url
            image = await Task.detached { NSImage(contentsOf: url) }.value
        }
        .accessibilityLabel("Picture")
    }
}

/// What went with a message the person sent: pictures as pictures, other files by name.
/// A click opens the file in its own app.
struct SentAttachments: View {
    @Environment(AppModel.self) private var model
    let references: [Reference]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(references, id: \.self) { reference in
                if let url = model.fileURL(for: reference) {
                    Button { NSWorkspace.shared.open(url) } label: {
                        if reference.isPicture {
                            if references.count == 1 {
                                PictureThumbnail(url: url, side: 160, fit: CGSize(width: 320, height: 240))
                            } else {
                                PictureThumbnail(url: url, side: 96)
                            }
                        } else {
                            Label(url.lastPathComponent, systemImage: "doc")
                                .font(Theme.attachmentName)
                                .foregroundStyle(Theme.reference)
                                .lineLimit(1)
                                .padding(.horizontal, 10)
                                .frame(height: 28)
                                .background(Theme.reference.opacity(0.12), in: Capsule())
                        }
                    }
                    .buttonStyle(PressableStyle())
                    .help("Open \(url.lastPathComponent)")
                }
            }
        }
    }
}

/// A file a teammate wrote: its kind, name and size, and Save a copy, Show in Finder and Open.
struct FileCard: View {
    let url: URL
    @Environment(\.openURL) private var openURL
    @State private var hovering = false

    private var size: String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    static func symbol(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "md", "txt": "doc.text"
        case "csv", "xlsx", "numbers": "tablecells"
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "avif", "tiff": "photo"
        case "mp4", "mov", "m4v", "webm": "film"
        case "mp3", "m4a", "wav", "aac": "waveform"
        case "pdf": "doc.richtext"
        case "html", "json", "swift", "js", "ts", "py", "sh", "css": "chevron.left.forwardslash.chevron.right"
        default: "doc"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Button {
                if let link = FileLink.url(for: url) { openURL(link) }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: Self.symbol(for: url))
                        .font(Theme.Glyph.attachment)
                        .foregroundStyle(Theme.secondary)
                        .frame(width: 40, height: 40)
                        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(url.lastPathComponent)
                            .font(Theme.rowTitle)
                            .foregroundStyle(Theme.text)
                            .underline(hovering)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(size)
                            .font(Theme.meta)
                            .foregroundStyle(Theme.tertiary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .onHover { hovering = $0 }
            .clickable()
            .help("Look at \(url.lastPathComponent)")
            HStack(spacing: 2) {
                RenderAction(title: "Save a copy…", icon: "square.and.arrow.down", action: saveCopy)
                RenderAction(title: "Show in Finder", icon: "folder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                RenderAction(title: "Open", icon: "arrow.up.forward.square") { NSWorkspace.shared.open(url) }
            }
        }
        .padding(10)
        .frame(maxWidth: 380, alignment: .leading)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(url.lastPathComponent), \(size)")
    }

    private func saveCopy() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = url.lastPathComponent
        guard panel.runModal() == .OK, let target = panel.url else { return }
        try? FileManager.default.removeItem(at: target)
        try? FileManager.default.copyItem(at: url, to: target)
    }
}
