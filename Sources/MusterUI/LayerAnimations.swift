import AppKit
import SwiftUI

/// MusterSnapshot sets `MusterDrawnFaces`: a picture of a window does not show layers that Core
/// Animation moves, so views that animate as layers draw themselves as they are at that moment.
enum LayerMotion {
    static let drawnInstead = UserDefaults.standard.bool(forKey: "MusterDrawnFaces")
}

/// Three dots that breathe in turn, moved by Core Animation outside the app.
///
/// Drawn by a SwiftUI timeline, each of their 12 frames a second redrew the whole window on the
/// main thread: with a teammate at work, its dots alone kept about a core busy. As layers, a frame
/// costs the app nothing.
struct PulsingDots: NSViewRepresentable {
    var color: Color
    var diameter: CGFloat
    /// From the start of one dot to the start of the next.
    var step: CGFloat
    /// How faint a dot is at its dimmest, 0...1; it rises to full.
    var floor: Double
    /// Held at `still` when the person asked for less motion.
    var moving: Bool
    var still: Double = 0.7

    func makeNSView(context: Context) -> DotsView { DotsView() }

    func updateNSView(_ view: DotsView, context: Context) {
        view.show(color: NSColor(color), diameter: diameter, step: step, floor: floor, moving: moving, still: still)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DotsView, context: Context) -> CGSize? {
        CGSize(width: step * 2 + diameter, height: diameter)
    }
}

final class DotsView: NSView {
    private let dots = [CALayer(), CALayer(), CALayer()]
    private var color: NSColor?
    private var shown: (diameter: CGFloat, step: CGFloat, floor: Double, moving: Bool, still: Double)?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for dot in dots { layer?.addSublayer(dot) }
    }

    required init?(coder: NSCoder) { nil }

    /// Called on every SwiftUI update of the view around it: touches the layers only when what
    /// they show changes. Touching them each time made a streaming reply lay the window out
    /// again on every piece.
    func show(color: NSColor, diameter: CGFloat, step: CGFloat, floor: Double, moving: Bool, still: Double) {
        if color != self.color {
            self.color = color
            paint()
        }
        if let shown, shown == (diameter, step, floor, moving, still) { return }
        shown = (diameter, step, floor, moving, still)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, dot) in dots.enumerated() {
            dot.frame = CGRect(x: CGFloat(index) * step, y: 0, width: diameter, height: diameter)
            dot.cornerRadius = diameter / 2
            dot.removeAnimation(forKey: "pulse")
            dot.opacity = Float(moving ? floor : still)
            guard moving else { continue }
            // The same breath as before: up and down in 0.83 s, each dot a fifth of a second late.
            let period = 1 / 1.2
            let samples = 24
            let pulse = CAKeyframeAnimation(keyPath: "opacity")
            pulse.values = (0...samples).map { sample in
                let t = Double(sample) / Double(samples) * period
                return floor + (1 - floor) * max(0, sin(t * 2.4 * .pi))
            }
            pulse.duration = period
            pulse.repeatCount = .infinity
            pulse.calculationMode = .linear
            pulse.beginTime = CACurrentMediaTime() + Double(index) * 0.5 / 2.4
            pulse.fillMode = .backwards
            dot.add(pulse, forKey: "pulse")
        }
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// Layer colors do not follow light and dark by themselves: resolved for the current look.
    private func paint() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for dot in dots { dot.backgroundColor = color?.cgColor }
        }
        CATransaction.commit()
    }
}

/// A line of text with a soft light passing over it, the way a status line says work is going
/// on. Core Animation moves the light, so a frame costs the app nothing: drawn by a SwiftUI
/// timeline at 30 frames a second, it redrew the whole window on each, about a core while a
/// teammate was thinking.
struct ShimmerLabel: NSViewRepresentable {
    let text: String
    var font: NSFont = Theme.shimmerNS
    var base: Color
    var light: Color
    /// Held plain, in `base`, when the person asked for less motion.
    var moving: Bool

    func makeNSView(context: Context) -> ShimmerView { ShimmerView() }

    func updateNSView(_ view: ShimmerView, context: Context) {
        view.show(text: text, font: font, base: NSColor(base), light: NSColor(light), moving: moving)
    }

    /// As wide as the words, up to what is offered; one line tall.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ShimmerView, context: Context) -> CGSize? {
        let natural = (text as NSString).size(withAttributes: [.font: font])
        let width = min(ceil(natural.width) + 1, proposal.width ?? .infinity)
        return CGSize(width: width, height: ceil(font.ascender - font.descender + font.leading))
    }
}

final class ShimmerView: NSView {
    private let baseText = CATextLayer()
    private let lightText = CATextLayer()
    private let band = CAGradientLayer()
    private var colors: (base: NSColor, light: NSColor) = (.tertiaryLabelColor, .labelColor)
    private var moving = false

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for text in [baseText, lightText] {
            text.truncationMode = .middle
            text.isWrapped = false
            layer?.addSublayer(text)
        }
        // A band a third as wide as the line: clear, then the light, then clear.
        band.startPoint = CGPoint(x: 0, y: 0.5)
        band.endPoint = CGPoint(x: 1, y: 0.5)
        band.colors = [NSColor.clear.cgColor, NSColor.white.cgColor, NSColor.clear.cgColor]
        // At rest the light sits before the line, so a still picture shows it plain.
        band.locations = [-0.45, -0.3, -0.15]
        lightText.mask = band
    }

    required init?(coder: NSCoder) { nil }

    private var shown: (text: String, font: NSFont, scale: CGFloat)?

    /// Called on every SwiftUI update of the view around it: touches the layers only when what
    /// they show changes, and never asks for layout (AppKit lays it out when its size changes).
    func show(text: String, font: NSFont, base: NSColor, light: NSColor, moving: Bool) {
        if base != colors.base || light != colors.light {
            colors = (base, light)
            paint()
        }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        if shown?.text != text || shown?.font != font || shown?.scale != scale {
            shown = (text, font, scale)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for layer in [baseText, lightText] {
                layer.string = text
                layer.font = font
                layer.fontSize = font.pointSize
                layer.contentsScale = scale
            }
            CATransaction.commit()
        }
        if lightText.isHidden == moving { lightText.isHidden = !moving }
        if moving != self.moving || (moving && band.animation(forKey: "pass") == nil) {
            self.moving = moving
            band.removeAnimation(forKey: "pass")
            if moving {
                // Crossing the line every 1.8 s, as before.
                let pass = CABasicAnimation(keyPath: "locations")
                pass.fromValue = [-0.45, -0.3, -0.15]
                pass.toValue = [1.15, 1.3, 1.45]
                pass.duration = 1.8
                pass.repeatCount = .infinity
                band.add(pass, forKey: "pass")
            }
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in [baseText, lightText] { layer.frame = bounds }
        band.frame = bounds
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    private func paint() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            baseText.foregroundColor = colors.base.cgColor
            lightText.foregroundColor = colors.light.cgColor
        }
        CATransaction.commit()
    }
}

/// A voice note's bars while it plays, a wave running through them left to right. Core Animation
/// moves them: drawn by a SwiftUI timeline at 30 frames a second, the wave redrew the whole window
/// on each frame for as long as the note played.
struct LiveVoiceWave: NSViewRepresentable {
    /// Each bar's height at its loudest, 0...1 of the view's height.
    let heights: [Double]
    var color: Color

    func makeNSView(context: Context) -> VoiceWaveView { VoiceWaveView() }

    func updateNSView(_ view: VoiceWaveView, context: Context) {
        view.show(heights: heights, color: NSColor(color))
    }
}

final class VoiceWaveView: NSView {
    private var bars: [CALayer] = []
    private var heights: [Double] = []
    private var color: NSColor?
    /// The size the bars were last laid out and animated for.
    private var laidOut: CGSize?

    /// The same wave as the drawn one: a bar is `0.45 + 0.55·|sin(5.5·t − 0.42·index)|` of its
    /// height, so it repeats every π / 5.5 seconds and each bar runs 0.42 / 5.5 s behind the last.
    static let speed = 5.5
    static let lag = 0.42
    static func level(_ phase: Double) -> Double { 0.45 + 0.55 * abs(sin(phase)) }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    /// Called on every SwiftUI update of the view around it: touches the layers only when what
    /// they show changes.
    func show(heights: [Double], color: NSColor) {
        if heights != self.heights {
            self.heights = heights
            for bar in bars { bar.removeFromSuperlayer() }
            bars = heights.map { _ in CALayer() }
            for bar in bars { layer?.addSublayer(bar) }
            laidOut = nil
            needsLayout = true
            paint()
        }
        if color != self.color {
            self.color = color
            paint()
        }
    }

    override func layout() {
        super.layout()
        guard laidOut != bounds.size, !bars.isEmpty else { return }
        laidOut = bounds.size
        let step = bounds.width / Double(bars.count)
        let width = max(2, step * 0.55)
        let period = .pi / Self.speed
        let samples = 24
        let now = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, bar) in bars.enumerated() {
            let full = heights[index] * bounds.height
            let height = { (level: Double) in max(width, full * level) }
            bar.bounds = CGRect(x: 0, y: 0, width: width, height: height(Self.level(0)))
            bar.position = CGPoint(x: Double(index) * step + step / 2, y: bounds.midY)
            bar.cornerRadius = width / 2
            let wave = CAKeyframeAnimation(keyPath: "bounds.size.height")
            wave.values = (0...samples).map { sample in
                height(Self.level(Double(sample) / Double(samples) * .pi))
            }
            wave.duration = period
            wave.repeatCount = .infinity
            wave.calculationMode = .linear
            // Each bar a little behind the one before it, so the wave travels to the right.
            let behind = (Double(index) * Self.lag / Self.speed).truncatingRemainder(dividingBy: period)
            wave.beginTime = now
            wave.timeOffset = period - behind
            bar.add(wave, forKey: "wave")
        }
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// Layer colors do not follow light and dark by themselves: resolved for the current look.
    private func paint() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for bar in bars { bar.backgroundColor = color?.cgColor }
        }
        CATransaction.commit()
    }
}

/// `ActivityBars` while they move: three bars rising and falling in turn, as layers.
struct LiveLevelBars: NSViewRepresentable {
    var color: Color
    var scale: CGFloat

    func makeNSView(context: Context) -> LevelBarsView { LevelBarsView() }

    func updateNSView(_ view: LevelBarsView, context: Context) {
        view.show(color: NSColor(color), scale: scale)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LevelBarsView, context: Context) -> CGSize? {
        CGSize(width: LevelBarsView.size.width * scale, height: LevelBarsView.size.height * scale)
    }
}

final class LevelBarsView: NSView {
    private let bars = [CALayer(), CALayer(), CALayer()]
    private var color: NSColor?
    private var scale: CGFloat?

    static let size = CGSize(width: 11.5, height: 12)
    /// A bar is `4 + 8·(sin(5.2·t + 1.9·index) + 1) / 2` points tall, so it repeats every
    /// 2π / 5.2 seconds and each bar runs 1.9 / 5.2 s ahead of the one before it.
    static let speed = 5.2
    static let lead = 1.9

    /// A bar's height at `time`, or at rest (half way) without one.
    static func height(_ index: Int, at time: Double?) -> Double {
        guard let time else { return height(phase: .pi) }
        return height(phase: time * speed + Double(index) * lead)
    }

    private static func height(phase: Double) -> Double { 4 + 8 * (sin(phase) + 1) / 2 }

    /// Where a bar of this height sits, centred on the view's middle.
    static func bar(_ index: Int, height: Double, scale: CGFloat) -> CGRect {
        CGRect(x: Double(index) * 4.5, y: (size.height - height) / 2, width: 2.5, height: height)
            .applying(CGAffineTransform(scaleX: scale, y: scale))
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for bar in bars { layer?.addSublayer(bar) }
    }

    required init?(coder: NSCoder) { nil }

    /// Called on every SwiftUI update of the view around it: touches the layers only when what
    /// they show changes.
    func show(color: NSColor, scale: CGFloat) {
        if color != self.color {
            self.color = color
            paint()
        }
        guard scale != self.scale else { return }
        self.scale = scale
        let period = 2 * .pi / Self.speed
        let samples = 32
        let now = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, bar) in bars.enumerated() {
            let rest = Self.bar(index, height: Self.height(index, at: nil), scale: scale)
            bar.bounds = CGRect(origin: .zero, size: rest.size)
            bar.position = CGPoint(x: rest.midX, y: rest.midY)
            bar.cornerRadius = rest.width / 2
            bar.removeAnimation(forKey: "level")
            let level = CAKeyframeAnimation(keyPath: "bounds.size.height")
            level.values = (0...samples).map { sample in
                Self.height(phase: Double(sample) / Double(samples) * 2 * .pi) * scale
            }
            level.duration = period
            level.repeatCount = .infinity
            level.calculationMode = .linear
            // Each bar a little ahead of the one before it.
            level.beginTime = now
            level.timeOffset = (Double(index) * Self.lead / Self.speed).truncatingRemainder(dividingBy: period)
            bar.add(level, forKey: "level")
        }
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// Layer colors do not follow light and dark by themselves: resolved for the current look.
    private func paint() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for bar in bars { bar.backgroundColor = color?.cgColor }
        }
        CATransaction.commit()
    }
}


/// A status dot with a breathing halo, animated on Core Animation layers so approval cards in the
/// main window never trigger SwiftUI display-list updates on every frame (ADR 0050).
struct LivePulseDot: NSViewRepresentable {
    let color: Color
    let pulsing: Bool
    let size: CGFloat

    func makeNSView(context: Context) -> PulseDotView { PulseDotView() }

    func updateNSView(_ view: PulseDotView, context: Context) {
        view.show(color: NSColor(color), pulsing: pulsing, size: size)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PulseDotView, context: Context) -> CGSize? {
        CGSize(width: size, height: size)
    }
}

final class PulseDotView: NSView {
    private let halo = CALayer()
    private let core = CALayer()
    private var color: NSColor?
    private var shown: (pulsing: Bool, size: CGFloat)?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.addSublayer(halo)
        layer?.addSublayer(core)
    }

    required init?(coder: NSCoder) { nil }

    func show(color: NSColor, pulsing: Bool, size: CGFloat) {
        if color != self.color {
            self.color = color
            paint()
        }
        if let shown, shown == (pulsing, size) { return }
        shown = (pulsing, size)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        core.frame = rect
        core.cornerRadius = size / 2
        halo.bounds = rect
        halo.position = CGPoint(x: size / 2, y: size / 2)
        halo.cornerRadius = size / 2
        halo.removeAllAnimations()
        halo.isHidden = !pulsing || LayerMotion.drawnInstead
        if pulsing, !LayerMotion.drawnInstead {
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 1.0
            scale.toValue = 2.2
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.45
            fade.toValue = 0.0
            let group = CAAnimationGroup()
            group.animations = [scale, fade]
            group.duration = 1.3
            group.repeatCount = .infinity
            group.timingFunction = CAMediaTimingFunction(name: .easeOut)
            halo.add(group, forKey: "pulse")
        }
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    private func paint() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let cg = color?.cgColor
            core.backgroundColor = cg
            halo.backgroundColor = cg
        }
        CATransaction.commit()
    }
}
