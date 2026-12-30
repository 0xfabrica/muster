import AppKit
import MusterCore
import SwiftUI

/// A field of dots lit from one side, in one ink. Still, it is a single small picture. Moving, its
/// frames are made once, off the main actor, and Core Animation plays them in the window server, so
/// it costs the app nothing while it runs (ADR 0050).
struct DotField: View {
    var light: DotLight
    var ink: Color = Theme.text
    var moving = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        DotFieldLayer(light: light, ink: ink, moving: moving && !reduceMotion && !LayerMotion.drawnInstead)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct DotFieldLayer: NSViewRepresentable {
    let light: DotLight
    let ink: Color
    let moving: Bool

    func makeNSView(context: Context) -> DotFieldView { DotFieldView() }

    func updateNSView(_ view: DotFieldView, context: Context) {
        view.show(light, ink: ink.resolve(in: context.environment).cgColor, moving: moving)
    }
}

final class DotFieldView: NSView {
    private struct Shown: Equatable {
        var light: DotLight
        var ink: CGColor
        var moving: Bool
        var columns = 0
        var rows = 0
    }

    private var wanted: Shown?
    private var shown: Shown?
    private var picture: CGImage?
    private var frames: Task<Void, Never>?
    /// Exactly the picture's size, so every dot lands on whole points. Its own layer, not the view's:
    /// AppKit resets the scale of that one when the window changes screen.
    private let dots = CALayer()

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = LayerMotion.drawnInstead ? .onSetNeedsDisplay : .never
        layer?.masksToBounds = true
        dots.magnificationFilter = .nearest
        dots.anchorPoint = .zero
        layer?.addSublayer(dots)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ light: DotLight, ink: CGColor, moving: Bool) {
        wanted = Shown(light: light, ink: ink, moving: moving)
        refresh()
    }

    override func layout() {
        super.layout()
        refresh()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            frames?.cancel()
            dots.removeAllAnimations()
            shown = nil
        } else {
            refresh()
        }
    }

    /// Draws again only when what it shows changes: SwiftUI updates it with everything around it.
    private func refresh() {
        guard window != nil, var next = wanted, bounds.width > 1, bounds.height > 1 else { return }
        next.columns = Int((bounds.width / Theme.Dots.pitch).rounded(.up))
        next.rows = Int((bounds.height / Theme.Dots.pitch).rounded(.up))
        guard next != shown else { return }
        let moved = shown.map { $0.light != next.light } ?? false
        shown = next
        frames?.cancel()
        let first = Self.picture(DotDither.cells(next.light, columns: next.columns, rows: next.rows), columns: next.columns, rows: next.rows, ink: next.ink)
        picture = first
        if LayerMotion.drawnInstead {
            needsDisplay = true
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        dots.removeAnimation(forKey: "drift")
        // The light going from one place to another is a short fade; then nothing runs in the app.
        if moved, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CATransition()
            fade.duration = 0.6
            dots.add(fade, forKey: "move")
        }
        dots.frame = CGRect(x: 0, y: 0, width: CGFloat(next.columns) * Theme.Dots.pitch, height: CGFloat(next.rows) * Theme.Dots.pitch)
        dots.contents = first
        guard next.moving else { return }
        frames = Task { [weak self] in
            let cells = await Self.loop(next.light, columns: next.columns, rows: next.rows)
            guard !Task.isCancelled, let self else { return }
            let pictures = cells.compactMap { Self.picture($0, columns: next.columns, rows: next.rows, ink: next.ink) }
            guard pictures.count == cells.count else { return }
            let drift = CAKeyframeAnimation(keyPath: "contents")
            drift.values = pictures
            drift.calculationMode = .discrete
            drift.duration = Double(pictures.count) / Theme.Dots.framesPerSecond
            drift.repeatCount = .infinity
            self.dots.add(drift, forKey: "drift")
        }
    }

    @concurrent private nonisolated static func loop(_ light: DotLight, columns: Int, rows: Int) async -> [[UInt8]] {
        var frames: [[UInt8]] = []
        for index in 0..<Theme.Dots.frames {
            if Task.isCancelled { return [] }
            frames.append(DotDither.cells(light, columns: columns, rows: rows, phase: Double(index) / Double(Theme.Dots.frames)))
        }
        return frames
    }

    /// Two pixels a cell each way: the dot, and the gaps beside and under it.
    private static func picture(_ cells: [UInt8], columns: Int, rows: Int, ink: CGColor) -> CGImage? {
        guard cells.count == columns * rows,
              let color = ink.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components,
              color.count >= 4 else { return nil }
        let width = columns * 2, height = rows * 2
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for row in 0..<rows {
            for column in 0..<columns {
                let alpha = Double(cells[row * columns + column]) * color[3]
                guard alpha > 0 else { continue }
                let at = (row * 2 * width + column * 2) * 4
                pixels[at] = UInt8(color[0] * alpha)
                pixels[at + 1] = UInt8(color[1] * alpha)
                pixels[at + 2] = UInt8(color[2] * alpha)
                pixels[at + 3] = UInt8(alpha)
            }
        }
        guard let data = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }

    /// Snapshots only: a picture of a window does not show what a layer holds.
    override func draw(_ dirtyRect: NSRect) {
        guard LayerMotion.drawnInstead, let picture, let context = NSGraphicsContext.current?.cgContext else { return }
        context.interpolationQuality = .none
        let size = CGSize(width: CGFloat(picture.width) * Theme.Dots.dot, height: CGFloat(picture.height) * Theme.Dots.dot)
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(picture, in: CGRect(origin: .zero, size: size))
    }
}
