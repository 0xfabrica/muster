import AppKit
import AVKit
import MusterCore
import SwiftUI

/// A picture, video or sound in the chat: one a teammate made or saved in its folder, or one a
/// connected app left at an address. What is on this Mac shows at once. What is not waits for a
/// click: loading it would tell its server the chat was read.
struct MediaRenderCard: View, Equatable {
    let kind: RichBlock.MediaKind
    let alt: String
    let rawURL: String

    @Environment(\.localFileRoot) private var root
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var previewRequested = false
    @State private var copied = false
    @State private var saving = SaveState.idle
    @State private var player: AVPlayer?
    @State private var videoFailed = false
    /// Width over height, once known, so a reel stands up and a film lies down.
    @State private var ratio: CGFloat?
    @State private var length: String?
    @State private var expandedImage = false
    @State private var still: NSImage?
    @State private var localFailed = false
    @State private var attempt = 0

    private enum SaveState { case idle, running, done, failed }

    nonisolated static func == (lhs: MediaRenderCard, rhs: MediaRenderCard) -> Bool {
        lhs.kind == rhs.kind && lhs.alt == rhs.alt && lhs.rawURL == rhs.rawURL
    }

    /// A path names a file inside the teammate's folder and nothing else on the Mac.
    private func resolve() -> URL? {
        if rawURL.contains("://") { return URL(string: rawURL) }
        return root.flatMap { FileLink.file(for: rawURL, in: $0) }
    }

    private var fileExtension: String { (URL(string: rawURL)?.pathExtension ?? (rawURL as NSString).pathExtension).lowercased() }
    private var isSound: Bool { ["mp3", "m4a", "wav", "aac"].contains(fileExtension) }

    private func detail(_ url: URL?) -> String {
        var parts = fileExtension.isEmpty || fileExtension.count > 5 ? [] : [fileExtension.uppercased()]
        if let length { parts.append(length) }
        if let url, !url.isFileURL { parts.append((url.host() ?? "").replacingOccurrences(of: "www.", with: "")) }
        if saving == .failed { parts.append("Could not save") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let url = resolve()
        let video = kind == .video
        VStack(spacing: 0) {
            RenderBar(title: alt.isEmpty ? (isSound ? "Sound" : video ? "Video" : "Image") : alt,
                      icon: isSound ? "waveform" : video ? "film" : "photo", detail: detail(url)) {
                if player != nil { RenderAction(title: "Stop", icon: "stop.fill", action: stopPlayback) }
                if let url {
                    if url.isFileURL {
                        RenderAction(title: "Show in Finder", icon: "folder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    } else {
                        RenderAction(title: "Copy link", icon: "link", confirmed: copied, action: copyURL)
                    }
                    RenderAction(title: saving == .running ? "Saving…" : "Save a copy…",
                                 icon: saving == .running ? "hourglass" : "square.and.arrow.down",
                                 confirmed: saving == .done, confirmation: "Saved") { save(url) }
                        .disabled(saving == .running)
                    RenderAction(title: "Open in default app", icon: "arrow.up.right.square") { NSWorkspace.shared.open(url) }
                }
            }
            if let url {
                if video { videoBody(url) } else { imageBody(url) }
            } else {
                Text("This file is not in the teammate's folder any more.")
                    .font(Theme.rowDetail).foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 22)
            }
        }
        .renderPanel()
        .animation(reduceMotion ? nil : Theme.Render.transition, value: player == nil)
        .animation(reduceMotion ? nil : Theme.Render.transition, value: previewRequested)
        .settles($copied, to: false, after: 1.4)
        .task(id: saving) {
            guard saving == .done || saving == .failed else { return }
            try? await Task.sleep(for: .seconds(2.4))
            if !Task.isCancelled { saving = .idle }
        }
        .onDisappear(perform: stopPlayback)
    }

    // MARK: Video and sound

    @ViewBuilder
    private func videoBody(_ url: URL) -> some View {
        Group {
            if let player {
                VideoPlayer(player: player)
                    .task { await monitorPlaybackHealth(player) }
            } else {
                MediaCover(video: true, still: still, label: coverLabel) {
                    // macOS cannot play WebM itself; the person's browser or player can.
                    if fileExtension == "webm" { NSWorkspace.shared.open(url) } else { startPlayback(url) }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .modifier(MediaShape(ratio: isSound ? nil : ratio, height: isSound ? Theme.Render.soundHeight : Theme.Render.mediaHeight))
        .task(id: attempt) { if url.isFileURL, !isSound { await loadPoster(url) } }
    }

    private var coverLabel: String {
        if fileExtension == "webm" { return "Open in default app" }
        if videoFailed { return "Could not play it · Retry" }
        return isSound ? "Play sound" : "Play video"
    }

    private func loadPoster(_ url: URL) async {
        let asset = AVURLAsset(url: url)
        if let seconds = try? await asset.load(.duration).seconds, seconds.isFinite, seconds > 0 {
            length = Duration.seconds(seconds.rounded()).formatted(.time(pattern: .minuteSecond))
        }
        if let cached = RenderCache.cachedLocalImage(for: url) {
            show(cached)
            return
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1400, height: 1400)
        // A little way in: the first frame of a film is often black.
        guard let frame = try? await generator.image(at: CMTime(seconds: 0.4, preferredTimescale: 600)).image,
              !Task.isCancelled else { return }
        let poster = NSImage(cgImage: frame, size: NSSize(width: frame.width, height: frame.height))
        RenderCache.storeLocalImage(poster, for: url)
        show(poster)
    }

    private func show(_ image: NSImage) {
        still = image
        if image.size.height > 0 { ratio = image.size.width / image.size.height }
    }

    /// Watches the active `AVPlayerItem` until it becomes ready or fails, releasing the player
    /// cleanly when a hosted video URL has expired or cannot stream.
    private func monitorPlaybackHealth(_ activePlayer: AVPlayer) async {
        guard let item = activePlayer.currentItem else { return }
        for _ in 0..<40 {
            guard !Task.isCancelled, player === activePlayer else { return }
            switch item.status {
            case .readyToPlay:
                let size = item.presentationSize
                if size.width > 0, size.height > 0 { ratio = size.width / size.height }
                return
            case .failed:
                videoFailed = true
                stopPlayback()
                return
            case .unknown:
                try? await Task.sleep(for: .milliseconds(250))
            @unknown default:
                return
            }
        }
        guard !Task.isCancelled, player === activePlayer, item.status != .readyToPlay else { return }
        videoFailed = true
        stopPlayback()
    }

    private func startPlayback(_ url: URL) {
        videoFailed = false
        let avPlayer = AVPlayer(url: url)
        player = avPlayer
        avPlayer.play()
    }

    private func stopPlayback() {
        player?.pause()
        player = nil
    }

    // MARK: Pictures

    @ViewBuilder
    private func imageBody(_ url: URL) -> some View {
        Group {
            if url.isFileURL {
                Group {
                    if let still {
                        preview(Image(nsImage: still), url: url)
                    } else if localFailed {
                        retry
                    } else {
                        Color.clear
                    }
                }
                .task(id: attempt) { await loadLocal(url) }
            } else if !previewRequested {
                MediaCover(video: false, still: nil, label: "Load image") { previewRequested = true }
            } else {
                AsyncImage(url: url, transaction: Transaction(animation: reduceMotion ? nil : Theme.settle)) { phase in
                    switch phase {
                    case let .success(image): preview(image, url: url)
                    case .failure: retry
                    default: ProgressView("Loading image…").controlSize(.small)
                    }
                }.id(attempt)
            }
        }
        .frame(maxWidth: .infinity, minHeight: still == nil ? Theme.Render.mediaHeight : 0)
    }

    private var retry: some View {
        MediaCover(video: false, still: nil, label: "Could not load it · Retry") {
            localFailed = false
            attempt += 1
        }
    }

    private func preview(_ image: Image, url: URL) -> some View {
        Button { expandedImage = true } label: {
            image.resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: Theme.Render.tallestMedia)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").padding(8)
                        .background(.regularMaterial, in: Circle()).padding(10)
                }
        }
        .buttonStyle(PressableStyle()).clickable().help("Expand image")
        .sheet(isPresented: $expandedImage) {
            MediaImageLightbox(title: alt.isEmpty ? "Image Preview" : alt, url: url, image: image)
        }
    }

    private func loadLocal(_ url: URL) async {
        if let cached = RenderCache.cachedLocalImage(for: url) {
            still = cached
            return
        }
        let decoded = await Task.detached(priority: .userInitiated) {
            RenderCache.decodeThumbnail(at: url, maxPixelSize: 1400)
        }.value
        guard !Task.isCancelled else { return }
        if let decoded { RenderCache.storeLocalImage(decoded, for: url) }
        still = decoded
        localFailed = decoded == nil
    }

    // MARK: Actions

    private func copyURL() {
        Pasteboard.copy(rawURL)
        copied = true
    }

    /// Addresses from picture and video services expire, so a copy is one click away.
    private func save(_ url: URL) {
        let panel = NSSavePanel()
        let name = url.lastPathComponent
        panel.nameFieldStringValue = name.contains(".") ? name : (alt.isEmpty ? "Untitled" : alt) + (kind == .video ? ".mp4" : ".png")
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let target = panel.url else { return }
        saving = .running
        Task {
            do {
                try await Self.copy(url, to: target)
                saving = .done
            } catch {
                saving = .failed
            }
        }
    }

    @concurrent
    private static func copy(_ url: URL, to target: URL) async throws {
        let files = FileManager.default
        // Beside its place first, so a download that fails leaves what was there.
        let part = target.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).part")
        defer { try? files.removeItem(at: part) }
        if url.isFileURL {
            try files.copyItem(at: url, to: part)
        } else {
            let (temporary, response) = try await URLSession.shared.download(from: url)
            guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true else { throw URLError(.badServerResponse) }
            try files.moveItem(at: temporary, to: part)
        }
        if files.fileExists(atPath: target.path) {
            _ = try files.replaceItemAt(target, withItemAt: part)
        } else {
            try files.moveItem(at: part, to: target)
        }
    }
}

/// The pictures, videos and sounds a step left in the teammate's folder.
struct StepMedia: View {
    let files: [String]
    var caption = ""

    var body: some View {
        ForEach(files, id: \.self) { path in
            let ext = (path as NSString).pathExtension.lowercased()
            let video = ["mp4", "mov", "m4v", "webm", "mp3", "m4a", "wav"].contains(ext)
            MediaRenderCard(kind: video ? .video : .image, alt: caption.isEmpty ? (path as NSString).lastPathComponent : caption, rawURL: path)
                .equatable()
        }
    }
}

/// A video keeps its own shape once it is known; before that, and for sound, a fixed height.
private struct MediaShape: ViewModifier {
    let ratio: CGFloat?
    let height: CGFloat

    func body(content: Content) -> some View {
        if let ratio {
            content.aspectRatio(ratio, contentMode: .fit).frame(maxHeight: Theme.Render.tallestMedia)
        } else {
            content.frame(height: height)
        }
    }
}

/// What stands in until a click: a frame of a video on this Mac, or a drawing. Nothing is fetched.
private struct MediaCover: View {
    let video: Bool
    let still: NSImage?
    let label: String
    let action: () -> Void
    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            ZStack {
                if let still {
                    Image(nsImage: still).resizable().scaledToFit()
                } else {
                Canvas { context, size in
                    let w = size.width, h = size.height
                    let ink = Theme.Render.landscape
                    if video {
                        for i in -28...28 {
                            let x = CGFloat(i) / 28
                            let amplitude = (0.25 + 0.65 * abs(sin(x * 8))) * (0.4 + 0.6 * abs(cos(x * 21)))
                            let height = max(3, h * 0.65 * amplitude * (1 - abs(x)))
                            let bar = CGRect(x: w * (0.5 + 0.48 * x) - 2, y: (h - height) / 2, width: 4, height: height)
                            context.fill(Path(roundedRect: bar, cornerRadius: 2), with: .color(ink.opacity(0.26)))
                        }
                    } else {
                        context.fill(Path(ellipseIn: CGRect(x: w * 0.72, y: h * 0.16, width: 46, height: 46)),
                                     with: .color(ink.opacity(0.14)))
                        for i in 0..<4 {
                            let y = h * (0.42 + CGFloat(i) * 0.14)
                            let offset = i.isMultiple(of: 2) ? h * 0.38 : -h * 0.38
                            var path = Path()
                            path.move(to: CGPoint(x: 0, y: y))
                            path.addCurve(to: CGPoint(x: w, y: y), control1: CGPoint(x: w * 0.36, y: y - offset),
                                          control2: CGPoint(x: w * 0.62, y: y + offset))
                            path.addLine(to: CGPoint(x: w, y: h))
                            path.addLine(to: CGPoint(x: 0, y: h))
                            path.closeSubpath()
                            context.fill(path, with: .color(ink.opacity(0.09)))
                        }
                    }
                }
                .scaleEffect(hover && !reduceMotion ? 1.04 : 1)
                }
                VStack(spacing: 9) {
                    Image(systemName: label.hasSuffix("Retry") ? "arrow.clockwise" : video ? "play.fill" : "photo")
                        .font(Theme.Render.coverIcon)
                        .frame(width: Theme.Render.coverButton, height: Theme.Render.coverButton)
                        .foregroundStyle(Theme.userText)
                        .background(Theme.userBubble, in: Circle())
                        .scaleEffect(hover && !reduceMotion ? 1.08 : 1)
                    Text(label).font(Theme.cardTitle).foregroundStyle(Theme.text)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Theme.Render.surface.opacity(0.9), in: Capsule())
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.hairline.shown(when: hover))
            .clipped().contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .buttonStyle(PressableStyle()).clickable()
        .onHover { hover = $0 }
        .animation(reduceMotion ? nil : Theme.Render.transition, value: hover)
    }
}

private struct MediaImageLightbox: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let url: URL?
    let image: Image
    @State private var zoom: CGFloat = 1
    /// The picture again with room to zoom in: the chat's own copy is made for the chat.
    @State private var sharp: NSImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title)
                    .font(Theme.title)
                    .foregroundStyle(Theme.text)
                Spacer()
                RenderAction(title: "Zoom out", icon: "minus.magnifyingglass") { zoom -= 0.5 }
                    .disabled(zoom <= 1)
                RenderAction(title: "Fit", icon: "arrow.down.right.and.arrow.up.left", showTitle: true) { zoom = 1 }
                    .disabled(zoom == 1)
                RenderAction(title: "Zoom in", icon: "plus.magnifyingglass") { zoom += 0.5 }
                    .disabled(zoom >= 4)
                if let url {
                    Button("Open") { NSWorkspace.shared.open(url) }
                        .buttonStyle(SecondaryButtonStyle())
                }
                Button("Done") { dismiss() }
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            Rectangle().fill(Theme.hairline).frame(height: 1)
            GeometryReader { proxy in
                ScrollView([.horizontal, .vertical]) {
                    (sharp.map(Image.init(nsImage:)) ?? image).resizable().scaledToFit()
                        .frame(width: proxy.size.width * zoom, height: proxy.size.height * zoom)
                }
                .defaultScrollAnchor(.center)
                .animation(reduceMotion ? nil : Theme.Render.transition, value: zoom)
            }
        }
        .frame(width: 880, height: 640)
        .sheetSurface()
        .task {
            guard let url, url.isFileURL else { return }
            sharp = await Task.detached(priority: .userInitiated) { RenderCache.decodeThumbnail(at: url, maxPixelSize: 4096) }.value
        }
    }
}
