import AppKit
import MusterCore
import SwiftUI

/// A teammate keeps its silhouette while its eyes blink and follow the pointer.
private struct AvatarsStillKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Avatars that are not the point of the view (Settings, the menu bar, the notch) sit still
    /// unless they are working: a few animated faces kept the whole app redrawing 30 times a second.
    public var avatarsStill: Bool {
        get { self[AvatarsStillKey.self] }
        set { self[AvatarsStillKey.self] = newValue }
    }
}

public struct AgentAvatar: View {
    public nonisolated enum Mood: Equatable, Sendable { case idle, working, worried, happy }

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.avatarsStill) private var still
    @Environment(\.pointer) private var pointer
    @Environment(\.colorScheme) private var scheme

    let agent: Agent
    let size: CGFloat
    let mood: Mood
    /// Where the eyes look when idle, in -1...1 (x, y). Nil lets them drift on their own.
    let gaze: CGPoint?

    /// Where the eyes are now, eased toward where they want to be: no jumps, ever.
    @State private var eyes = EyeMotion()
    @State private var hovered = false

    /// Held still: no blinking, drifting or breathing, so nothing is drawn again until it changes.
    /// A working teammate always moves, and so does one whose card the pointer is in.
    private var reduceMotion: Bool { systemReduceMotion || (still && mood != .working && !hovered && pointer?.location == nil) }

    private var shouldBreathe: Bool {
        !systemReduceMotion && size >= 20 && (!still || mood == .working || hovered)
    }

    private var shouldAnimateBody: Bool {
        !systemReduceMotion && size >= 22 && (!still || mood == .working || hovered || pointer?.location != nil)
    }

    /// Keep `LiveFace` mounted for medium/large interactive avatars even while idle/still so hovering
    /// never swaps an `Image` for an `NSView` (which caused a 1-frame flicker). Fixed-gaze thumbnails
    /// outside a gaze block (`gaze != nil && pointer == nil`) stay static `Image`s with zero `NSView`s.
    private var usesStaticStillView: Bool {
        reduceMotion && !shouldBreathe && (systemReduceMotion || size < 24 || (gaze != nil && pointer == nil))
    }

    public init(agent: Agent, size: CGFloat = 36, mood: Mood = .idle, gaze: CGPoint? = nil) {
        self.agent = agent
        self.size = size
        self.mood = mood
        self.gaze = gaze
    }

    public var body: some View {
        let painter = FacePainter(agent: agent, mood: mood, gaze: gaze, still: reduceMotion, eyes: eyes)
        let fur = Fur(look: agent.look, custom: agent.customLook, finish: agent.resolvedFinish, tint: agent.tint, size: size)
        Group {
            if LayerMotion.drawnInstead {
                // For pictures of the window (MusterSnapshot): the face as it is at this moment.
                ZStack {
                    fur.equatable()
                    Canvas { canvas, canvasSize in painter.drawEyes(painter.face(at: .now), in: canvasSize, context: &canvas) }
                }
            } else if usesStaticStillView {
                // Still: two cached CGImages (fur + face), with no geometry or Canvas work on redraws,
                // so scrolling through long threads and sidebars keeps CPU near zero.
                ZStack {
                    fur.equatable()
                    StillFace(agent: agent, size: size, mood: mood, gaze: gaze, painter: painter)
                        .equatable()
                }
            } else if let pointer {
                // Live inside a gaze block: only pay for `GeometryReader` when pointer tracking is active.
                GeometryReader { proxy in
                    // Where the pointer pulls the eyes changes as the pointer moves, not every frame.
                    let toward = pointer.location.map { PointerGaze.look(from: proxy.frame(in: .named(Pointer.space)), at: $0) }
                    liveFace(painter: painter, toward: toward)
                }
            } else {
                // Live outside a gaze block: skip `GeometryReader` layout overhead completely.
                liveFace(painter: painter, toward: nil)
            }
        }
        .frame(width: size, height: size)
        .onHover { hovered = $0 }
        .accessibilityHidden(true)
    }

    private func liveFace(painter: FacePainter, toward: (look: CGPoint, weight: CGFloat)?) -> some View {
        LiveFace(
            spec: FaceSpec(
                agentID: agent.id, look: agent.look, custom: agent.customLook,
                eyeStyle: agent.resolvedEyeStyle, finish: agent.resolvedFinish,
                tint: agent.tint, size: size,
                dark: scheme == .dark, mood: mood, gaze: gaze, still: reduceMotion,
                breathes: shouldBreathe, animatesBody: shouldAnimateBody,
                toward: toward?.look, weight: toward?.weight ?? 0,
                hovered: hovered
            ),
            painter: painter, breath: 2.2 + painter.phase / 6
        )
    }
}

/// Static blushes + eyes rendered once into `FacePictures` and blitted as an `Image`.
/// Prevents idle avatars in the sidebar, pickers, and scrolled history from invoking SwiftUI `Canvas`.
private struct StillFace: View, Equatable {
    @Environment(\.displayScale) private var scale
    let agent: Agent
    let size: CGFloat
    let mood: AgentAvatar.Mood
    let gaze: CGPoint?
    let painter: FacePainter

    nonisolated static func == (lhs: StillFace, rhs: StillFace) -> Bool {
        lhs.agent.id == rhs.agent.id
            && lhs.agent.look == rhs.agent.look
            && lhs.agent.customLook == rhs.agent.customLook
            && lhs.agent.resolvedEyeStyle == rhs.agent.resolvedEyeStyle
            && lhs.agent.resolvedFinish == rhs.agent.resolvedFinish
            && lhs.size == rhs.size
            && lhs.mood == rhs.mood
            && lhs.gaze == rhs.gaze
    }

    var body: some View {
        if let image = FacePictures.stillFace(painter: painter, size: size, scale: scale) {
            Image(decorative: image, scale: scale)
                .resizable()
                .frame(width: size, height: size)
        } else {
            Canvas { canvas, canvasSize in
                painter.drawEyes(painter.face(at: .distantPast), in: canvasSize, context: &canvas)
            }
        }
    }
}

/// Where a face looks, when it blinks, and how its eyes are drawn: everything about the eyes that
/// is not a view, so the face can be drawn inside a hosting view of its own.
struct FacePainter {
    let agent: Agent
    let mood: AgentAvatar.Mood
    let gaze: CGPoint?
    /// Held still: no blinking or drifting.
    let still: Bool
    let eyes: EyeMotion

    func drawEyes(_ face: Character.Face, in size: CGSize, context: inout GraphicsContext) {
        let place = placement(in: CGRect(origin: .zero, size: size))
        Character.drawFace(
            face,
            center: place.center,
            unit: size.width,
            spacing: place.share,
            scale: place.scale,
            tilt: tilt,
            style: agent.resolvedEyeStyle,
            finish: agent.resolvedFinish,
            context: &context
        )
    }

    /// Where the eyes sit in a face drawn in `rect`, how far apart (a share of the width) and how big.
    func placement(in rect: CGRect) -> (center: CGPoint, share: CGFloat, scale: CGFloat) {
        if let custom = agent.customLook {
            return (CGPoint(x: rect.minX + custom.eyeX / 100 * rect.width, y: rect.minY + (custom.eyeY + 3) / 100 * rect.height),
                    custom.eyeSpacing / 100, custom.eyeScale)
        }
        let center = Character.faceCenter(agent.look, in: rect)
        if agent.resolvedFinish == .flat && agent.resolvedEyeStyle == .classic {
            return Character.flatPlacement(center: center, unit: rect.width)
        }
        return (center, 0.15, 1)
    }

    /// How its eyes lean, its own for good: a little character, the same on every launch.
    var tilt: CGFloat {
        var random = Character.Seeded(agent.id.uuidString)
        if agent.resolvedFinish == .flat && agent.customLook == nil && agent.resolvedEyeStyle == .classic {
            return random.next(-0.37, -0.16)
        }
        return random.next(-0.34, 0.34)
    }

    /// Each teammate blinks on its own rhythm, so a crew never blinks in unison.
    var phase: Double {
        Double(abs(agent.id.hashValue % 1000)) / 1000 * 6
    }

    /// `toward` is where the pointer pulls the eyes, and how strongly (0 far away, 1 close by).
    func face(at date: Date, toward: (look: CGPoint, weight: CGFloat)? = nil) -> Character.Face {
        let t = still ? 0 : date.timeIntervalSinceReferenceDate + phase
        let blinkCycle = t.truncatingRemainder(dividingBy: 4.7)
        let openness = blinkCycle < 0.13 ? max(0.08, abs(blinkCycle - 0.065) / 0.065) : 1

        let look: CGPoint
        switch mood {
        case .working:
            // Thinking: eyes sweep side to side and glance up.
            look = CGPoint(x: sin(t * 2.1) * 0.9, y: -0.35 + cos(t * 1.3) * 0.25)
        case .idle, .worried, .happy:
            let drift = gaze ?? CGPoint(x: sin(t * 0.37) * 0.45, y: cos(t * 0.29) * 0.25)
            // A pointer close by wins over drifting; a fixed gaze (waiting for you) stays put.
            if let toward, gaze == nil {
                look = CGPoint(
                    x: drift.x + (toward.look.x - drift.x) * toward.weight,
                    y: drift.y + (toward.look.y - drift.y) * toward.weight
                )
            } else {
                look = drift
            }
        }
        return Character.Face(openness: openness, look: eyes.ease(toward: look, at: date), worried: mood == .worried, happy: mood == .happy)
    }
}

/// What a moving face shows, for `FaceView` to compare and to set its layers from.
struct FaceSpec: Equatable {
    var agentID: UUID
    var look: Look
    var custom: CustomLook?
    var eyeStyle: EyeStyle
    var finish: AvatarFinish
    var tint: Tint
    var size: CGFloat
    var dark: Bool
    var mood: AgentAvatar.Mood
    var gaze: CGPoint?
    /// The eyes hold still (no blinking or drifting); the breath may still go on.
    var still: Bool
    var breathes: Bool
    /// Per-character body choreography (spin, float, hop, tilt, sway, wobble).
    var animatesBody: Bool
    /// Where the pointer pulls the eyes, and how strongly: changes only as the pointer moves.
    var toward: CGPoint?
    var weight: CGFloat
    /// Smooth subtle 3D attentiveness lift when directly under the pointer (never flinches).
    var hovered: Bool = false
}

/// A face that moves, drawn the way the system animates: its fur and its eyes are pictures made
/// once, and Core Animation blinks them, sweeps them while the teammate works, drifts them while
/// it idles, and breathes the whole face, outside the app. Moved by SwiftUI instead, each frame of
/// a blink rebuilt the display list of the whole window: about a core while a teammate worked.
private struct LiveFace: NSViewRepresentable {
    let spec: FaceSpec
    let painter: FacePainter
    let breath: Double

    func makeNSView(context: Context) -> FaceView { FaceView() }

    func updateNSView(_ view: FaceView, context: Context) {
        view.show(spec, painter: painter, breath: breath)
    }

    /// The avatar's frame decides; nothing is measured.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: FaceView, context: Context) -> CGSize? {
        CGSize(width: spec.size, height: spec.size)
    }
}

final class FaceView: NSView {
    /// Perspective 3D container (`CATransformLayer`) carrying character-specific 3D glances, working motion, and hover springs.
    let motionLayer = CATransformLayer()
    /// Perspective 3D head-turn layer smoothly tracking the pointer in true 3D (`rotY` + `rotX` + `rotZ`).
    let leanLayer = CATransformLayer()
    private let breathLayer = CATransformLayer()
    /// Extruded 3D side-wall slices behind `furLayer`, allocated lazily only when 3D motion/turn
    /// activates and hidden once flat at rest so stationary avatars incur zero 3D GPU overdraw.
    private(set) var depthLayers: [CALayer] = []
    private var depthHideTask: Task<Void, Never>?
    private var depthBuiltKey: String?
    let furLayer = CALayer()
    private let blushLayer = CALayer()
    /// Moves both eyes together in front of the 3D body (`zPosition > 0`).
    private let gazeLayer = CALayer()
    private let eyeLayers = [CALayer(), CALayer()]
    /// The happy face's closed eyes, a picture of their own.
    private let happyLayer = CALayer()
    private var shown: FaceSpec?
    private var painter: FacePainter?
    private var breathDuration: Double = 2.4

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }
    /// Clicks go to whatever the face sits in.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        for sublayer in [furLayer, blushLayer, gazeLayer, happyLayer] { breathLayer.addSublayer(sublayer) }
        for eye in eyeLayers { gazeLayer.addSublayer(eye) }
        leanLayer.addSublayer(breathLayer)
        motionLayer.addSublayer(leanLayer)
        layer?.addSublayer(motionLayer)
    }

    deinit {
        depthHideTask?.cancel()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        // Another screen scale: the pictures are made again for it.
        if let spec = shown, let painter {
            shown = nil
            show(spec, painter: painter, breath: breathDuration)
        }
    }

    func show(_ spec: FaceSpec, painter: FacePainter, breath: Double) {
        guard spec != shown else { return }
        let previous = shown
        shown = spec
        self.painter = painter
        breathDuration = breath
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let rebuilt = previous?.agentID != spec.agentID || previous?.look != spec.look || previous?.custom != spec.custom
            || previous?.eyeStyle != spec.eyeStyle || previous?.finish != spec.finish
            || previous?.tint != spec.tint || previous?.size != spec.size || previous?.dark != spec.dark
            || previous?.mood != spec.mood
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if rebuilt { build(spec, painter: painter, scale: scale) }
        syncDepthShell(spec, scale: scale, immediate: rebuilt || previous == nil)
        CATransaction.commit()
        animate(spec, painter: painter, previous: rebuilt ? nil : previous, previousMood: previous?.mood)
    }

    /// Optimal 3D slice count for the avatar's rendered point size: 2 slices for small sidebar/room
    /// faces (max projected rim ~1.4–2pt) and 4 slices for large hero/gallery faces (sub-pixel smooth).
    private static func depthSliceCount(for size: CGFloat) -> Int {
        guard size >= 22 else { return 0 }
        return size >= 40 ? 4 : 2
    }

    /// Lazily populates and shows the 3D extruded rim only while the avatar is actively rotating or
    /// animating in 3D, hiding it cleanly once settled back to flat 0° so idle avatars cost zero overdraw.
    private func syncDepthShell(_ spec: FaceSpec, scale: CGFloat, immediate: Bool) {
        let count = spec.animatesBody ? Self.depthSliceCount(for: spec.size) : 0
        if count > 0 {
            depthHideTask?.cancel()
            depthHideTask = nil

            let bounds = CGRect(x: 0, y: 0, width: spec.size, height: spec.size)
            let depth = max(2.4, spec.size * CharacterMotion.profile(for: spec.look).depthRatio)
            let key = "\(spec.look.rawValue)|\(spec.custom?.path ?? "")|\(spec.finish.rawValue)|\(spec.tint.rawValue)|\(spec.size)|\(scale)|\(spec.dark)|\(count)"

            if depthLayers.count != count {
                for shell in depthLayers { shell.removeFromSuperlayer() }
                depthLayers = (0..<count).map { _ in
                    let layer = CALayer()
                    breathLayer.insertSublayer(layer, below: furLayer)
                    return layer
                }
                depthBuiltKey = nil
            }

            if depthBuiltKey != key {
                let scheme: ColorScheme = spec.dark ? .dark : .light
                let fur = Fur(look: spec.look, custom: spec.custom, finish: spec.finish, tint: spec.tint, size: spec.size)
                let shellImage = FurCache.depthShell(of: fur, scale: scale, scheme: scheme)
                for (idx, shell) in depthLayers.enumerated() {
                    shell.frame = bounds
                    shell.contentsScale = scale
                    shell.contents = shellImage
                    let fraction = CGFloat(count - idx) / CGFloat(count)
                    shell.zPosition = -depth * fraction
                    shell.isHidden = shellImage == nil
                }
                depthBuiltKey = key
            } else {
                for shell in depthLayers {
                    shell.isHidden = shell.contents == nil
                }
            }
        } else if !depthLayers.isEmpty {
            depthHideTask?.cancel()
            depthHideTask = nil
            if immediate {
                for shell in depthLayers { shell.isHidden = true }
            } else {
                depthHideTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(360))
                    guard let self, !Task.isCancelled, self.shown?.animatesBody != true else { return }
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    for shell in self.depthLayers { shell.isHidden = true }
                    CATransaction.commit()
                }
            }
        }
    }

    /// The pictures and where they sit: only when the face itself changes.
    private func build(_ spec: FaceSpec, painter: FacePainter, scale: CGFloat) {
        let size = spec.size
        let bounds = CGRect(x: 0, y: 0, width: size, height: size)
        let profile = CharacterMotion.profile(for: spec.look)
        let depth = max(2.4, size * profile.depthRatio)
        var perspective = CATransform3DIdentity
        perspective.m34 = -1.0 / max(180.0, size * 4.5)
        layer?.sublayerTransform = perspective

        motionLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        motionLayer.bounds = bounds
        motionLayer.position = CGPoint(x: size / 2, y: size / 2)
        leanLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        leanLayer.bounds = bounds
        leanLayer.position = CGPoint(x: size / 2, y: size / 2)
        // The breath grows from the face's bottom edge.
        breathLayer.anchorPoint = CGPoint(x: 0.5, y: 1)
        breathLayer.bounds = bounds
        breathLayer.position = CGPoint(x: size / 2, y: size)

        let scheme: ColorScheme = spec.dark ? .dark : .light
        let fur = Fur(look: spec.look, custom: spec.custom, finish: spec.finish, tint: spec.tint, size: size)
        let frontImage = size >= 22 && spec.finish == .flat
            ? FurCache.satinPicture(of: fur, scale: scale, scheme: scheme)
            : FurCache.picture(of: fur, scale: scale, scheme: scheme)

        depthBuiltKey = nil

        furLayer.frame = bounds
        furLayer.contentsScale = scale
        furLayer.contents = frontImage
        furLayer.zPosition = 0

        blushLayer.frame = bounds
        blushLayer.contentsScale = scale
        blushLayer.zPosition = depth * 0.25

        gazeLayer.frame = bounds
        gazeLayer.contentsScale = scale
        gazeLayer.zPosition = depth * 0.55

        happyLayer.frame = bounds
        happyLayer.contentsScale = scale
        happyLayer.zPosition = depth * 0.55

        let place = painter.placement(in: bounds)
        blushLayer.contents = spec.finish == .plush
            ? FacePictures.blushes(center: place.center, size: size, share: place.share, scale: scale)
            : nil

        let happy = spec.mood == .happy || spec.eyeStyle == .cheerful
        happyLayer.isHidden = !happy
        gazeLayer.isHidden = happy
        happyLayer.contents = happy ? FacePictures.happy(painter: painter, size: size, scale: scale) : nil
        guard !happy else { return }
        for (index, eye) in eyeLayers.enumerated() {
            let side: CGFloat = index == 0 ? -1 : 1
            let eyeSpec = Character.eyeSpec(
                style: spec.eyeStyle, side: side, unit: size, share: place.share, scale: place.scale, defaultTilt: painter.tilt
            )
            let picture = eyeSpec.isArc
                ? FacePictures.arcEye(width: eyeSpec.width, unit: size, finish: spec.finish, scale: scale)
                : FacePictures.bead(width: eyeSpec.width, height: eyeSpec.height, tilt: eyeSpec.tilt, unit: size, finish: spec.finish, scale: scale)
            eye.contents = picture.image
            eye.contentsScale = scale
            eye.bounds = CGRect(origin: .zero, size: picture.box)
            eye.position = CGPoint(x: place.center.x + eyeSpec.offsetX, y: place.center.y + eyeSpec.offsetY)
            eye.transform = CATransform3DMakeScale(1, Self.openness(spec, eye: eyeSpec), 1)
        }
    }

    /// How open the eyes are at rest: worried squints, and nothing closes below a round bead.
    private static func openness(_ spec: FaceSpec, eye: Character.EyeSpec) -> CGFloat {
        guard eye.canBlink else { return 1 }
        return max(min(1, eye.width / max(eye.height, 0.01)), spec.mood == .worried ? 0.7 : 1)
    }

    /// Blinks, gaze and breath, handed to Core Animation; nothing here runs in the app once set.
    private func animate(_ spec: FaceSpec, painter: FacePainter, previous: FaceSpec?, previousMood: AgentAvatar.Mood?) {
        let size = spec.size
        let reach = CGPoint(x: size * 0.085, y: size * 0.07)
        let now = CACurrentMediaTime()
        // The same clock the drawn face uses, so a face moves the same whichever way it is drawn.
        let t = Date.timeIntervalSinceReferenceDate + painter.phase

        if previous == nil || spec.breathes != previous?.breathes || spec.look != previous?.look {
            breathLayer.removeAnimation(forKey: "breath")
            if spec.breathes {
                let breath = CABasicAnimation(keyPath: "transform")
                breath.fromValue = CATransform3DIdentity
                breath.toValue = CATransform3DMakeScale(1.01, 0.988, 1)
                breath.duration = breathDuration
                breath.autoreverses = true
                breath.repeatCount = .infinity
                breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                breath.beginTime = now - t.truncatingRemainder(dividingBy: breathDuration * 2)
                breath.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 24)
                breathLayer.add(breath, forKey: "breath")
            }
        }

        // While the pointer is actively pulling an idle avatar, pause the ambient idle glance
        // smoothly so the character gives undivided, tremor-free 3D attention to the cursor.
        let pointerActive = spec.animatesBody && spec.gaze == nil && spec.mood != .working
            && ((spec.toward != nil && spec.weight > 0) || spec.hovered)
        let previousPointerActive = previous.map { prev in
            prev.animatesBody && prev.gaze == nil && prev.mood != .working
                && ((prev.toward != nil && prev.weight > 0) || prev.hovered)
        }
        let wantsAmbient = spec.animatesBody && !pointerActive

        if previous == nil || wantsAmbient != (previous?.animatesBody == true && previousPointerActive == false)
            || spec.look != previous?.look || spec.mood != previous?.mood || spec.size != previous?.size {
            if wantsAmbient {
                CharacterMotion.applyAmbient(
                    look: spec.look,
                    mood: spec.mood,
                    size: size,
                    phase: t,
                    now: now,
                    motionLayer: motionLayer
                )
            } else {
                CharacterMotion.settleAmbient(motionLayer: motionLayer, animated: previous != nil && spec.animatesBody)
            }
        }

        // Entering happy mood (e.g. patting the avatar or finishing work) plays a smooth 0->peak->0 3D gesture.
        if let previousMood, spec.mood == .happy, previousMood != .happy, spec.animatesBody {
            CharacterMotion.playTapGesture(look: spec.look, size: size, motionLayer: motionLayer)
        }

        // True 3D head-turn toward the pointer: rotates the 3D CATransformLayer smoothly with zero flinch.
        let pointerChanged = previous == nil || spec.toward != previous?.toward || spec.weight != previous?.weight
            || spec.hovered != previous?.hovered || spec.animatesBody != previous?.animatesBody || spec.gaze != previous?.gaze
        if pointerChanged {
            CATransaction.begin()
            CATransaction.setAnimationDuration(previous == nil ? 0 : 0.28)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            if spec.animatesBody, spec.gaze == nil, ((spec.toward != nil && spec.weight > 0) || spec.hovered) {
                let target = spec.toward ?? .zero
                let w = spec.toward != nil ? spec.weight : 0
                leanLayer.transform = CharacterMotion.headTurnTransform(look: spec.look, toward: target, weight: w, hovered: spec.hovered)
            } else {
                leanLayer.transform = CATransform3DIdentity
            }
            CATransaction.commit()
        }

        guard spec.mood != .happy && spec.eyeStyle != .cheerful else { return }

        if previous == nil || spec.still != previous?.still {
            // Blinks: every 4.7 s, shut for a moment, on each teammate's own rhythm.
            let place = painter.placement(in: CGRect(x: 0, y: 0, width: size, height: size))
            for (index, eye) in eyeLayers.enumerated() {
                eye.removeAnimation(forKey: "blink")
                let side: CGFloat = index == 0 ? -1 : 1
                let eyeSpec = Character.eyeSpec(
                    style: spec.eyeStyle, side: side, unit: size, share: place.share, scale: place.scale, defaultTilt: painter.tilt
                )
                guard !spec.still, eyeSpec.canBlink else { continue }
                let open = Self.openness(spec, eye: eyeSpec)
                let shut = min(0.28, eyeSpec.width / max(eyeSpec.height, 0.01))
                let blink = CAKeyframeAnimation(keyPath: "transform.scale.y")
                blink.values = [open, shut, open, open]
                blink.keyTimes = [0, NSNumber(value: 0.065 / 4.7), NSNumber(value: 0.13 / 4.7), 1]
                blink.duration = 4.7
                blink.repeatCount = .infinity
                blink.beginTime = now - t.truncatingRemainder(dividingBy: 4.7)
                blink.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 60, preferred: 30)
                eye.add(blink, forKey: "blink")
            }
        }

        // Where the eyes look.
        let drift = { (t: Double) -> CGPoint in CGPoint(x: sin(t * 0.37) * 0.45, y: cos(t * 0.29) * 0.25) }
        func sweep(_ keyPath: String, key: String, period: Double, rate: CAFrameRateRange, value: @escaping (Double) -> Double) {
            let steps = 24
            let animation = CAKeyframeAnimation(keyPath: keyPath)
            animation.values = (0...steps).map { value(Double($0) / Double(steps) * period) }
            animation.duration = period
            animation.calculationMode = .cubic
            animation.repeatCount = .infinity
            animation.beginTime = now - t.truncatingRemainder(dividingBy: period)
            animation.preferredFrameRateRange = rate
            gazeLayer.add(animation, forKey: key)
        }
        func moves(_ spec: FaceSpec) -> Bool {
            !spec.still && spec.gaze == nil && (spec.mood == .working || spec.toward == nil || spec.weight == 0)
        }
        if moves(spec) {
            // Sweeping while it works, drifting while it idles: set once, left to run.
            if let previous, moves(previous), previous.mood == spec.mood { return }
            gazeLayer.removeAnimation(forKey: "gaze.x")
            gazeLayer.removeAnimation(forKey: "gaze.y")
            CATransaction.begin()
            CATransaction.setAnimationDuration(previous == nil ? 0 : 0.24)
            gazeLayer.transform = CATransform3DIdentity
            CATransaction.commit()
            if spec.mood == .working {
                let workingRate = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 45)
                sweep("transform.translation.x", key: "gaze.x", period: 2 * .pi / 2.1, rate: workingRate) { sin($0 * 2.1) * 0.9 * reach.x }
                sweep("transform.translation.y", key: "gaze.y", period: 2 * .pi / 1.3, rate: workingRate) { (-0.35 + cos($0 * 1.3) * 0.25) * reach.y }
            } else {
                let idleRate = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 24)
                sweep("transform.translation.x", key: "gaze.x", period: 2 * .pi / 0.37, rate: idleRate) { drift($0).x * reach.x }
                sweep("transform.translation.y", key: "gaze.y", period: 2 * .pi / 0.29, rate: idleRate) { drift($0).y * reach.y }
            }
            return
        }
        // Remove only the idle/working sweep animations so in-flight pointer tracking never stutters.
        gazeLayer.removeAnimation(forKey: "gaze.x")
        gazeLayer.removeAnimation(forKey: "gaze.y")
        let look: CGPoint
        if spec.still {
            look = spec.gaze ?? (spec.mood == .working ? CGPoint(x: 0, y: -0.1) : CGPoint(x: 0, y: 0.25))
        } else if let gaze = spec.gaze {
            // A fixed gaze (waiting for you) stays put.
            look = gaze
        } else {
            // The pointer close by wins over drifting.
            let here = drift(t), toward = spec.toward ?? here
            look = CGPoint(x: here.x + (toward.x - here.x) * spec.weight, y: here.y + (toward.y - here.y) * spec.weight)
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(previous == nil ? 0 : 0.2)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        gazeLayer.transform = CATransform3DMakeTranslation(look.x * reach.x, look.y * reach.y, 0)
        CATransaction.commit()
    }
}

/// The pictures a moving face is made of, drawn by the same code as the still face, made once.
@MainActor
enum FacePictures {
    private static var cache: [String: CGImage] = [:]

    private static func render(_ key: String, size: CGSize, scale: CGFloat, draw: @escaping (inout GraphicsContext, CGSize) -> Void) -> CGImage? {
        if let image = cache[key] { return image }
        let renderer = ImageRenderer(content: Canvas { context, canvasSize in draw(&context, canvasSize) }
            .frame(width: size.width, height: size.height))
        renderer.scale = scale
        guard let image = renderer.cgImage else { return nil }
        if cache.count > 512 { cache.removeAll() }
        cache[key] = image
        return image
    }

    /// One eye, open, in a square with room for its shadow; its lean is in the picture.
    static func bead(
        width: CGFloat, height: CGFloat, tilt: CGFloat, unit: CGFloat, finish: AvatarFinish, scale: CGFloat
    ) -> (image: CGImage?, box: CGSize) {
        let side = max(width, height) * 1.6 + unit * 0.06
        let box = CGSize(width: side, height: side)
        let image = render("bead|\(width)|\(height)|\(tilt)|\(unit)|\(finish.rawValue)|\(scale)", size: box, scale: scale) { context, size in
            Character.drawBead(
                at: CGPoint(x: size.width / 2, y: size.height / 2),
                width: width, height: height, tilt: tilt, unit: unit,
                finish: finish, context: &context
            )
        }
        return (image, box)
    }

    /// One upturned happy arc (for `.wink` right eye), cached in its own square.
    static func arcEye(width: CGFloat, unit: CGFloat, finish: AvatarFinish, scale: CGFloat) -> (image: CGImage?, box: CGSize) {
        let side = width * 2.4 + unit * 0.08
        let box = CGSize(width: side, height: side)
        let image = render("arc|\(width)|\(unit)|\(finish.rawValue)|\(scale)", size: box, scale: scale) { context, size in
            Character.drawArcEye(at: CGPoint(x: size.width / 2, y: size.height / 2), width: width, unit: unit, finish: finish, context: &context)
        }
        return (image, box)
    }

    static func blushes(center: CGPoint, size: CGFloat, share: CGFloat, scale: CGFloat) -> CGImage? {
        guard size >= 24 else { return nil }
        return render("blush|\(center.x)|\(center.y)|\(size)|\(share)|\(scale)", size: CGSize(width: size, height: size), scale: scale) { context, _ in
            Character.drawBlushes(center: center, unit: size, share: share, context: &context)
        }
    }

    private static func placementKey(_ painter: FacePainter, size: CGFloat) -> String {
        let place = painter.placement(in: CGRect(x: 0, y: 0, width: size, height: size))
        return "\(place.center.x)|\(place.center.y)|\(place.share)|\(place.scale)|\(painter.agent.resolvedFinish.rawValue)"
    }

    static func happy(painter: FacePainter, size: CGFloat, scale: CGFloat) -> CGImage? {
        let key = "happy|\(placementKey(painter, size: size))|\(size)|\(scale)"
        return render(key, size: CGSize(width: size, height: size), scale: scale) { context, canvasSize in
            painter.drawEyes(Character.Face(happy: true), in: canvasSize, context: &context)
        }
    }

    /// Cached static face (blushes + eyes) for idle/still avatars so scrolling past never runs `Canvas`.
    static func stillFace(painter: FacePainter, size: CGFloat, scale: CGFloat) -> CGImage? {
        guard size > 0 else { return nil }
        let gazeKey = painter.gaze.map { "\($0.x),\($0.y)" } ?? "auto"
        let key = "still|\(placementKey(painter, size: size))|\(painter.agent.resolvedEyeStyle.rawValue)|\(painter.tilt)|\(painter.mood)|\(gazeKey)|\(size)|\(scale)"
        let snapshot = Character.Face(
            openness: 1,
            look: painter.gaze ?? (painter.mood == .working ? CGPoint(x: 0, y: -0.1) : CGPoint(x: 0, y: 0.25)),
            worried: painter.mood == .worried,
            happy: painter.mood == .happy
        )
        return render(key, size: CGSize(width: size, height: size), scale: scale) { context, canvasSize in
            painter.drawEyes(snapshot, in: canvasSize, context: &context)
        }
    }
}

/// A teammate's body, as a picture made once per shape, color, finish, size, screen scale and appearance.
///
/// The fur is drawn with blurs. Drawn live, any animation anywhere in the window (three dots at
/// 12 frames a second, the eyes, the breath) made the window's surface redraw, and every face's
/// blurs were worked out again on each frame: a whole core while a teammate worked. As a picture,
/// a frame only places it.
private struct Fur: View, Equatable {
    let look: Look
    let custom: CustomLook?
    let finish: AvatarFinish
    let tint: Tint
    let size: CGFloat
    @Environment(\.displayScale) private var scale
    @Environment(\.colorScheme) private var scheme

    nonisolated static func == (a: Fur, b: Fur) -> Bool {
        a.look == b.look && a.custom == b.custom && a.finish == b.finish && a.tint == b.tint && a.size == b.size
    }

    var body: some View {
        if let picture = FurCache.picture(of: self, scale: scale, scheme: scheme) {
            Image(decorative: picture, scale: scale)
                .resizable()
                .frame(width: size, height: size)
        } else {
            canvas.drawingGroup()
        }
    }

    /// The drawing itself, for the picture and for when one cannot be made.
    var canvas: some View {
        Canvas { canvas, canvasSize in
            let rect = CGRect(origin: .zero, size: canvasSize)
            if let custom {
                Character.drawBody(
                    Character.body(custom, in: rect), seed: custom.path, color: Theme.avatarColor(tint, finish: finish),
                    finish: finish, in: rect, context: &canvas
                )
            } else {
                Character.drawBody(look: look, color: Theme.avatarColor(tint, finish: finish), finish: finish, in: rect, context: &canvas)
            }
        }
    }
}

/// Every face's fur, made once per launch for each way it is shown. A crew is a handful of shapes
/// at a few sizes; the cap only guards against something unforeseen.
@MainActor
private enum FurCache {
    private static var pictures: [String: CGImage] = [:]

    static func picture(of fur: Fur, scale: CGFloat, scheme: ColorScheme) -> CGImage? {
        guard fur.size > 0 else { return nil }
        let key = "\(fur.look.rawValue)|\(fur.custom?.path ?? "")|\(fur.finish.rawValue)|\(fur.tint.rawValue)|\(fur.size)|\(scale)|\(scheme == .dark)"
        if let picture = pictures[key] { return picture }
        let renderer = ImageRenderer(content: fur.canvas
            .frame(width: fur.size, height: fur.size)
            .environment(\.colorScheme, scheme))
        renderer.scale = scale
        guard let picture = renderer.cgImage else { return nil }
        if pictures.count > 512 { pictures.removeAll() }
        pictures[key] = picture
        return picture
    }

    /// Flat silhouette with a whisper-soft top-left satin 3D dome sheen so it reads as sculpted vinyl in 3D.
    static func satinPicture(of fur: Fur, scale: CGFloat, scheme: ColorScheme) -> CGImage? {
        guard fur.size > 0 else { return nil }
        let key = "satin|\(fur.look.rawValue)|\(fur.custom?.path ?? "")|\(fur.tint.rawValue)|\(fur.size)|\(scale)|\(scheme == .dark)"
        if let picture = pictures[key] { return picture }
        let base = Theme.avatarColor(fur.tint, finish: .flat)
        let satinView = Canvas { canvas, canvasSize in
            let rect = CGRect(origin: .zero, size: canvasSize)
            let path: Path = if let custom = fur.custom {
                Character.body(custom, in: rect)
            } else {
                Character.body(fur.look, in: rect.insetBy(dx: rect.width * 0.01, dy: rect.width * 0.01), finish: .flat)
            }
            canvas.fill(path, with: .color(base))
            // Soft pillowy 3D highlight top-left + gentle bottom-right grounding shade, clipped to silhouette.
            var clipped = canvas
            clipped.clip(to: path)
            clipped.fill(
                path,
                with: .radialGradient(
                    Gradient(colors: [Color.white.opacity(scheme == .dark ? 0.10 : 0.13), Color.clear]),
                    center: CGPoint(x: rect.width * 0.34, y: rect.height * 0.26),
                    startRadius: 0,
                    endRadius: rect.width * 0.60
                )
            )
            clipped.fill(
                path,
                with: .linearGradient(
                    Gradient(colors: [Color.clear, Color.black.opacity(scheme == .dark ? 0.11 : 0.06)]),
                    startPoint: CGPoint(x: rect.width * 0.35, y: rect.height * 0.48),
                    endPoint: CGPoint(x: rect.width * 0.85, y: rect.height * 0.98)
                )
            )
        }
        let renderer = ImageRenderer(content: satinView
            .frame(width: fur.size, height: fur.size)
            .environment(\.colorScheme, scheme))
        renderer.scale = scale
        guard let picture = renderer.cgImage else { return nil }
        if pictures.count > 384 { pictures.removeAll() }
        pictures[key] = picture
        return picture
    }

    /// Single shared shaded silhouette for the 3D extruded side-wall slices behind the avatar body.
    /// Sharing one cached bitmap across slices cuts depth texture RAM & GPU uploads by 3×.
    static func depthShell(of fur: Fur, scale: CGFloat, scheme: ColorScheme) -> CGImage? {
        guard fur.size > 0 else { return nil }
        let key = "shell|\(fur.look.rawValue)|\(fur.custom?.path ?? "")|\(fur.finish.rawValue)|\(fur.tint.rawValue)|\(fur.size)|\(scale)|\(scheme == .dark)"
        if let picture = pictures[key] { return picture }
        let base = Theme.avatarColor(fur.tint, finish: fur.finish)
        let fraction: CGFloat = scheme == .dark ? 0.30 : 0.21
        let shaded = Color(nsColor: NSColor(base).blended(withFraction: fraction, of: .black) ?? NSColor(base))
        let shellView = Canvas { canvas, canvasSize in
            let rect = CGRect(origin: .zero, size: canvasSize)
            let path: Path = if let custom = fur.custom {
                Character.body(custom, in: rect)
            } else {
                Character.body(fur.look, in: rect.insetBy(dx: rect.width * 0.01, dy: rect.width * 0.01), finish: .flat)
            }
            canvas.fill(path, with: .color(shaded))
        }
        let renderer = ImageRenderer(content: shellView
            .frame(width: fur.size, height: fur.size)
            .environment(\.colorScheme, scheme))
        renderer.scale = scale
        guard let picture = renderer.cgImage else { return nil }
        if pictures.count > 384 { pictures.removeAll() }
        pictures[key] = picture
        return picture
    }
}

/// Pure drawing, shared by the avatar and the app icon.
enum Character {
    struct Face {
        var openness: Double = 1
        var look: CGPoint = .zero
        var worried = false
        /// Just finished something: the eyes close into two little arcs.
        var happy = false
    }

    static func draw(look: Look, color: Color, in rect: CGRect, face: Face, context: inout GraphicsContext) {
        drawBody(look: look, color: color, finish: .flat, in: rect, context: &context)
        let place = flatPlacement(center: faceCenter(look, in: rect), unit: rect.width)
        drawFace(face, center: place.center, unit: rect.width, spacing: place.share, scale: place.scale,
                 tilt: -0.26, finish: .flat, context: &context)
    }

    static func flatPlacement(center: CGPoint, unit: CGFloat) -> (center: CGPoint, share: CGFloat, scale: CGFloat) {
        (CGPoint(x: center.x + unit * 0.035, y: center.y - unit * 0.045), 0.13, 1.12)
    }

    /// The character body: either studio-lit plush fur (cached once in `FurCache`) or crisp flat vector.
    static func drawBody(
        look: Look, color: Color, finish: AvatarFinish = .plush, in rect: CGRect, context: inout GraphicsContext
    ) {
        let unit = rect.width
        let inset = unit * (finish == .flat ? 0.01 : 0.03)
        let inner = rect.insetBy(dx: inset, dy: inset)
        drawBody(
            body(look, in: inner, finish: finish),
            accents: innerAccents(look, in: inner),
            seed: look.rawValue,
            color: color,
            finish: finish,
            in: rect,
            context: &context
        )
    }

    /// An imported outline, from its 100 × 100 box into the avatar's square.
    static func body(_ custom: CustomLook, in rect: CGRect) -> Path {
        let inner = rect.insetBy(dx: rect.width * 0.03, dy: rect.height * 0.03)
        func point(_ p: SVGPath.Point) -> CGPoint {
            CGPoint(x: inner.minX + p.x / 100 * inner.width, y: inner.minY + p.y / 100 * inner.height)
        }
        var path = Path()
        for command in (try? SVGPath.parse(custom.path)) ?? [] {
            switch command {
            case let .move(p): path.move(to: point(p))
            case let .line(p): path.addLine(to: point(p))
            case let .cubic(c1, c2, p): path.addCurve(to: point(p), control1: point(c1), control2: point(c2))
            case .close: path.closeSubpath()
            }
        }
        return path
    }

    static func drawBody(
        _ shape: Path, accents: Path? = nil, seed: String, color: Color, finish: AvatarFinish = .plush,
        in rect: CGRect, context: inout GraphicsContext
    ) {
        let unit = rect.width
        // One outline, the overlaps of a shape built from circles merged away, so shading that
        // follows the edge does not also draw the seams inside.
        let outline = Path(shape.cgPath.normalized())

        if finish == .flat {
            context.fill(outline, with: .color(color))
            if let accents {
                context.drawLayer { layer in
                    layer.clip(to: outline)
                    layer.fill(accents, with: .color(.black.opacity(0.13)))
                }
            }
            return
        }

        let furry = unit >= 24
        var random = Seeded(seed)
        let center = CGPoint(x: rect.midX, y: rect.midY)

        // Contact shadow, under and a little below.
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: unit * 0.04))
            layer.fill(shape.offsetBy(dx: 0, dy: unit * 0.04), with: .color(.black.opacity(0.24)))
        }

        // A soft halo of fuzz: the body's own color, blurred past its edge, so the outline is
        // felt rather than drawn.
        if furry {
            context.drawLayer { layer in
                layer.addFilter(.blur(radius: unit * 0.025))
                layer.fill(outline, with: .color(color.opacity(0.9)))
            }
        }

        // Hairs that stand out past the edge: fine, curved, lighter at the tip.
        if furry {
            var placed = 0
            var tries = 0
            let wanted = Int(420 * (unit / 44)).clamped(to: 260...3_600)
            while placed < wanted, tries < wanted * 30 {
                tries += 1
                let point = CGPoint(x: rect.minX + random.next(0, 1) * unit, y: rect.minY + random.next(0, 1) * unit)
                let outward = atan2(point.y - center.y, point.x - center.x)
                let step = unit * 0.03
                let beyond = CGPoint(x: point.x + cos(outward) * step, y: point.y + sin(outward) * step)
                guard shape.contains(point), !shape.contains(beyond) else { continue }
                placed += 1
                let angle = outward + random.next(-0.5, 0.5)
                let length = unit * random.next(0.015, 0.035)
                let bend = random.next(-0.5, 0.5)
                let tip = CGPoint(x: point.x + cos(angle) * length, y: point.y + sin(angle) * length)
                let control = CGPoint(x: point.x + cos(angle + bend) * length * 0.6, y: point.y + sin(angle + bend) * length * 0.6)
                var hair = Path()
                hair.move(to: point)
                hair.addQuadCurve(to: tip, control: control)
                context.stroke(hair, with: .color(color.opacity(random.next(0.25, 0.6))),
                               style: StrokeStyle(lineWidth: max(0.5, unit * 0.008), lineCap: .round))
            }
        }

        context.fill(shape, with: .color(color))
        context.drawLayer { layer in
            layer.clip(to: shape)
            let whole = Path(rect)
            // Volume: light falls from above, the underside turns away from it.
            layer.fill(whole, with: .linearGradient(
                Gradient(stops: [
                    .init(color: .white.opacity(0.28), location: 0),
                    .init(color: .white.opacity(0), location: 0.44),
                    .init(color: .black.opacity(0), location: 0.56),
                    .init(color: .black.opacity(0.24), location: 1),
                ]),
                startPoint: CGPoint(x: rect.midX, y: rect.minY), endPoint: CGPoint(x: rect.midX, y: rect.maxY)
            ))
            // A broad soft highlight up and to the left, where the light lands first.
            layer.fill(whole, with: .radialGradient(
                Gradient(colors: [Color(red: 1, green: 0.99, blue: 0.95).opacity(0.36), .white.opacity(0)]),
                center: CGPoint(x: rect.minX + unit * 0.35, y: rect.minY + unit * 0.25),
                startRadius: 0, endRadius: unit * 0.44
            ))
            // Subtle warm bounce light along the lower-right turn: gives wool/felt roundness
            // without flattening the shadow. Baked once into `FurCache` so it costs zero frames.
            layer.fill(whole, with: .radialGradient(
                Gradient(colors: [Color(red: 1, green: 0.97, blue: 0.9).opacity(0.15), .white.opacity(0)]),
                center: CGPoint(x: rect.minX + unit * 0.74, y: rect.minY + unit * 0.8),
                startRadius: 0, endRadius: unit * 0.36
            ))
            // Soft recessed plush accents (e.g. inner ears on cat, bear, bunny) clipped under the fur.
            if let accents {
                layer.drawLayer { detail in
                    if furry { detail.addFilter(.blur(radius: unit * 0.014)) }
                    detail.fill(accents, with: .color(.black.opacity(0.16)))
                }
            }
            // The edges turn away: a soft darkening just inside the outline, all round.
            layer.drawLayer { edge in
                edge.addFilter(.blur(radius: unit * 0.05))
                edge.stroke(outline, with: .color(.black.opacity(0.28)), lineWidth: unit * 0.12)
            }
            guard furry else { return }
            // Fur: many short, fine, curved hairs, combed outward and a little down, some
            // catching the light and some in shade.
            let strands = Int(420 * (unit / 44) * (unit / 44)).clamped(to: 300...7_000)
            for index in 0..<strands {
                let point = CGPoint(x: rect.minX + random.next(0, 1) * unit, y: rect.minY + random.next(0, 1) * unit)
                let outward = atan2(point.y - center.y, point.x - center.x)
                let angle = outward * 0.6 + .pi / 2 * 0.4 + random.next(-0.6, 0.6)
                let length = unit * random.next(0.018, 0.04)
                let bend = random.next(-0.6, 0.6)
                let tip = CGPoint(x: point.x + cos(angle) * length, y: point.y + sin(angle) * length)
                let control = CGPoint(x: point.x + cos(angle + bend) * length * 0.5, y: point.y + sin(angle + bend) * length * 0.5)
                var hair = Path()
                hair.move(to: point)
                hair.addQuadCurve(to: tip, control: control)
                // Lit from above: the top catches more light, the bottom more shade.
                let height = (point.y - rect.minY) / unit
                let tone: Color = index % 3 == 0
                    ? .black.opacity(0.05 + 0.07 * height)
                    : .white.opacity(0.13 - 0.09 * height)
                layer.stroke(hair, with: .color(tone), style: StrokeStyle(lineWidth: max(0.45, unit * 0.0065), lineCap: .round))
            }
        }
    }

    /// The same fur for the same look on every launch: no randomness from the system.
    struct Seeded {
        private var state: UInt64

        init(_ seed: String) {
            state = seed.utf8.reduce(1_469_598_103_934_665_603) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        }

        mutating func next(_ low: CGFloat, _ high: CGFloat) -> CGFloat {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let unit = CGFloat(state >> 11) / CGFloat(1 << 53)
            return low + (high - low) * unit
        }
    }

    // MARK: Silhouettes (all fill the unit square without touching its edges)

    static func body(_ look: Look, in rect: CGRect, finish: AvatarFinish) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
        }
        func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGRect {
            CGRect(x: rect.minX + (x - r) * rect.width, y: rect.minY + (y - r) * rect.height,
                   width: 2 * r * rect.width, height: 2 * r * rect.height)
        }

        var path = Path()
        switch look {
        case .bloom where finish == .flat:
            // Seven petals of uneven size make the outline read even in a small room tile.
            for index in 0..<7 {
                let angle = Double(index) * 2 * .pi / 7 - 1.76
                let radius = index.isMultiple(of: 2) ? 0.193 : 0.175
                path.addEllipse(in: circle(0.5 + 0.29 * cos(angle), 0.5 + 0.29 * sin(angle), radius))
            }
            path.addEllipse(in: circle(0.5, 0.5, 0.35))
        case .pebble where finish == .flat:
            path.move(to: p(0.08, 0.42))
            path.addCurve(to: p(0.49, 0.06), control1: p(0.17, 0.2), control2: p(0.3, 0.04))
            path.addCurve(to: p(0.95, 0.52), control1: p(0.73, 0.08), control2: p(0.97, 0.28))
            path.addCurve(to: p(0.43, 0.94), control1: p(0.93, 0.81), control2: p(0.7, 0.97))
            path.addCurve(to: p(0.08, 0.42), control1: p(0.1, 0.9), control2: p(-0.04, 0.72))
            path.closeSubpath()
        case .bloom:
            // Six round petals around a full center.
            for index in 0..<6 {
                let angle = Double(index) / 6 * 2 * .pi - .pi / 2
                path.addEllipse(in: circle(0.5 + 0.24 * cos(angle), 0.5 + 0.24 * sin(angle), 0.235))
            }
            path.addEllipse(in: circle(0.5, 0.5, 0.3))
        case .pebble:
            // A soft, slightly tilted stone.
            let stone = RoundedRectangle(cornerRadius: rect.width * 0.36, style: .continuous)
                .path(in: rect.insetBy(dx: rect.width * 0.06, dy: rect.height * 0.1))
            path = stone.applying(
                CGAffineTransform(translationX: rect.midX, y: rect.midY)
                    .rotated(by: -0.12)
                    .translatedBy(x: -rect.midX, y: -rect.midY)
            )
        case .star:
            // Five soft points: curves through the tips, anchored on the inner corners.
            let points = 5
            func polar(_ radius: CGFloat, _ index: Double) -> CGPoint {
                let angle = index / Double(points) * 2 * .pi - .pi / 2
                return p(0.5 + radius * cos(angle), 0.53 + radius * sin(angle))
            }
            path.move(to: polar(0.27, 0.5))
            for index in 0..<points {
                path.addQuadCurve(to: polar(0.27, Double(index) + 1.5), control: polar(0.66, Double(index) + 1))
            }
            path.closeSubpath()
        case .drop:
            // A drop with its tip to the upper right.
            path.move(to: p(0.84, 0.1))
            path.addCurve(to: p(0.88, 0.58), control1: p(0.9, 0.3), control2: p(0.92, 0.45))
            path.addCurve(to: p(0.12, 0.58), control1: p(0.8, 1.02), control2: p(0.2, 1.02))
            path.addCurve(to: p(0.84, 0.1), control1: p(0.02, 0.2), control2: p(0.5, 0.06))
            path.closeSubpath()
        case .cloud:
            path.addEllipse(in: circle(0.3, 0.58, 0.22))
            path.addEllipse(in: circle(0.52, 0.42, 0.29))
            path.addEllipse(in: circle(0.74, 0.58, 0.2))
            path.addRoundedRect(
                in: CGRect(x: rect.minX + 0.1 * rect.width, y: rect.minY + 0.56 * rect.height,
                           width: 0.8 * rect.width, height: 0.3 * rect.height),
                cornerSize: CGSize(width: 0.15 * rect.width, height: 0.15 * rect.height)
            )
        case .arch:
            // Round on top, flat and steady below.
            let frame = CGRect(x: rect.minX + 0.12 * rect.width, y: rect.minY + 0.06 * rect.height,
                               width: 0.76 * rect.width, height: 0.86 * rect.height)
            path = UnevenRoundedRectangle(
                topLeadingRadius: frame.width / 2, bottomLeadingRadius: frame.width * 0.16,
                bottomTrailingRadius: frame.width * 0.16, topTrailingRadius: frame.width / 2,
                style: .continuous
            ).path(in: frame)
        case .cat:
            // Plump head with two soft triangular plush ears.
            path.addEllipse(in: CGRect(
                x: rect.minX + 0.10 * rect.width, y: rect.minY + 0.28 * rect.height,
                width: 0.80 * rect.width, height: 0.64 * rect.height
            ))
            // Left ear
            path.move(to: p(0.14, 0.48))
            path.addQuadCurve(to: p(0.20, 0.09), control: p(0.10, 0.20))
            path.addQuadCurve(to: p(0.45, 0.31), control: p(0.32, 0.10))
            path.closeSubpath()
            // Right ear (clockwise winding so `CGPath.normalized()` unions cleanly with the head)
            path.move(to: p(0.55, 0.31))
            path.addQuadCurve(to: p(0.80, 0.09), control: p(0.68, 0.10))
            path.addQuadCurve(to: p(0.86, 0.48), control: p(0.90, 0.20))
            path.closeSubpath()
        case .bear:
            // Round plush head with two cozy round ears.
            path.addEllipse(in: circle(0.22, 0.25, 0.16))
            path.addEllipse(in: circle(0.78, 0.25, 0.16))
            path.addEllipse(in: circle(0.50, 0.56, 0.38))
        case .bunny:
            // Plump body with two tall, softly splayed ears.
            func ear(centerX: CGFloat, angle: CGFloat) -> Path {
                let box = CGRect(
                    x: rect.minX + (centerX - 0.105) * rect.width,
                    y: rect.minY + 0.05 * rect.height,
                    width: 0.21 * rect.width,
                    height: 0.46 * rect.height
                )
                let pivot = CGPoint(x: box.midX, y: box.maxY)
                return Path(roundedRect: box, cornerRadius: box.width / 2, style: .continuous).applying(
                    CGAffineTransform(translationX: pivot.x, y: pivot.y)
                        .rotated(by: angle)
                        .translatedBy(x: -pivot.x, y: -pivot.y)
                )
            }
            path.addPath(ear(centerX: 0.34, angle: -0.14))
            path.addPath(ear(centerX: 0.66, angle: 0.14))
            path.addEllipse(in: circle(0.50, 0.63, 0.325))
        case .ghost:
            // Friendly dome top with three soft scalloped waves below.
            path.move(to: p(0.13, 0.80))
            path.addLine(to: p(0.13, 0.44))
            path.addCurve(to: p(0.50, 0.08), control1: p(0.13, 0.22), control2: p(0.29, 0.08))
            path.addCurve(to: p(0.87, 0.44), control1: p(0.71, 0.08), control2: p(0.87, 0.22))
            path.addLine(to: p(0.87, 0.80))
            path.addQuadCurve(to: p(0.68, 0.84), control: p(0.80, 0.96))
            path.addQuadCurve(to: p(0.50, 0.90), control: p(0.59, 0.78))
            path.addQuadCurve(to: p(0.32, 0.84), control: p(0.41, 0.78))
            path.addQuadCurve(to: p(0.13, 0.80), control: p(0.20, 0.96))
            path.closeSubpath()
        case .clover:
            // Four generous rounded petals around a plush center.
            for index in 0..<4 {
                let angle = Double(index) / 4 * 2 * .pi + .pi / 4
                path.addEllipse(in: circle(0.5 + 0.205 * cos(angle), 0.5 + 0.205 * sin(angle), 0.265))
            }
            path.addEllipse(in: circle(0.5, 0.5, 0.26))
        case .sprout:
            // Chubby rounded seed body topped with twin plush leaves.
            let seedFrame = CGRect(
                x: rect.minX + 0.13 * rect.width, y: rect.minY + 0.30 * rect.height,
                width: 0.74 * rect.width, height: 0.64 * rect.height
            )
            path.addPath(RoundedRectangle(cornerRadius: seedFrame.width * 0.46, style: .continuous).path(in: seedFrame))
            path.addRoundedRect(
                in: CGRect(x: rect.minX + 0.45 * rect.width, y: rect.minY + 0.17 * rect.height,
                           width: 0.10 * rect.width, height: 0.20 * rect.height),
                cornerSize: CGSize(width: 0.05 * rect.width, height: 0.05 * rect.height)
            )
            func leaf(cx: CGFloat, cy: CGFloat, angle: CGFloat) -> Path {
                let box = CGRect(
                    x: rect.minX + (cx - 0.145) * rect.width,
                    y: rect.minY + (cy - 0.085) * rect.height,
                    width: 0.29 * rect.width,
                    height: 0.17 * rect.height
                )
                return Path(ellipseIn: box).applying(
                    CGAffineTransform(translationX: box.midX, y: box.midY)
                        .rotated(by: angle)
                        .translatedBy(x: -box.midX, y: -box.midY)
                )
            }
            path.addPath(leaf(cx: 0.34, cy: 0.17, angle: 0.42))
            path.addPath(leaf(cx: 0.66, cy: 0.17, angle: -0.42))
        }
        return path
    }

    /// Subtle recessed plush accents (inner ears) baked once inside the clipped body.
    static func innerAccents(_ look: Look, in rect: CGRect) -> Path? {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
        }
        func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGRect {
            CGRect(x: rect.minX + (x - r) * rect.width, y: rect.minY + (y - r) * rect.height,
                   width: 2 * r * rect.width, height: 2 * r * rect.height)
        }
        var path = Path()
        switch look {
        case .cat:
            path.move(to: p(0.20, 0.36))
            path.addQuadCurve(to: p(0.23, 0.18), control: p(0.18, 0.24))
            path.addQuadCurve(to: p(0.35, 0.30), control: p(0.29, 0.19))
            path.closeSubpath()
            path.move(to: p(0.65, 0.30))
            path.addQuadCurve(to: p(0.77, 0.18), control: p(0.71, 0.19))
            path.addQuadCurve(to: p(0.80, 0.36), control: p(0.82, 0.24))
            path.closeSubpath()
            return path
        case .bear:
            path.addEllipse(in: circle(0.22, 0.25, 0.08))
            path.addEllipse(in: circle(0.78, 0.25, 0.08))
            return path
        case .bunny:
            func innerEar(centerX: CGFloat, angle: CGFloat) -> Path {
                let box = CGRect(
                    x: rect.minX + (centerX - 0.048) * rect.width,
                    y: rect.minY + 0.12 * rect.height,
                    width: 0.096 * rect.width,
                    height: 0.26 * rect.height
                )
                let pivot = CGPoint(x: box.midX, y: rect.minY + 0.51 * rect.height)
                return Path(roundedRect: box, cornerRadius: box.width / 2, style: .continuous).applying(
                    CGAffineTransform(translationX: pivot.x, y: pivot.y)
                        .rotated(by: angle)
                        .translatedBy(x: -pivot.x, y: -pivot.y)
                )
            }
            path.addPath(innerEar(centerX: 0.34, angle: -0.14))
            path.addPath(innerEar(centerX: 0.66, angle: 0.14))
            return path
        case .bloom, .pebble, .star, .drop, .cloud, .arch, .ghost, .clover, .sprout:
            return nil
        }
    }

    /// Where the eyes sit: a little above the optical center of each shape.
    static func faceCenter(_ look: Look, in rect: CGRect) -> CGPoint {
        let offset: CGPoint = switch look {
        case .bloom: CGPoint(x: 0.5, y: 0.5)
        case .pebble: CGPoint(x: 0.5, y: 0.5)
        case .star: CGPoint(x: 0.5, y: 0.56)
        case .drop: CGPoint(x: 0.48, y: 0.62)
        case .cloud: CGPoint(x: 0.5, y: 0.6)
        case .arch: CGPoint(x: 0.5, y: 0.48)
        case .cat: CGPoint(x: 0.5, y: 0.61)
        case .bear: CGPoint(x: 0.5, y: 0.57)
        case .bunny: CGPoint(x: 0.5, y: 0.65)
        case .ghost: CGPoint(x: 0.5, y: 0.48)
        case .clover: CGPoint(x: 0.5, y: 0.5)
        case .sprout: CGPoint(x: 0.5, y: 0.62)
        }
        return CGPoint(x: rect.minX + offset.x * rect.width, y: rect.minY + offset.y * rect.height)
    }

    /// Geometry for one eye (left: side == -1, right: side == +1) shared by static and live drawing.
    struct EyeSpec {
        var width: CGFloat
        var height: CGFloat
        var tilt: CGFloat
        var offsetX: CGFloat
        var offsetY: CGFloat
        var isArc = false
        var canBlink = true
    }

    static func eyeSpec(
        style: EyeStyle, side: CGFloat, unit: CGFloat, share: CGFloat, scale: CGFloat, defaultTilt: CGFloat
    ) -> EyeSpec {
        let (baseW, baseH, baseSpacing) = eyeMetrics(unit: unit, share: share, scale: scale)
        let baseY = -unit * 0.01
        switch style {
        case .classic:
            return EyeSpec(width: baseW, height: baseH, tilt: defaultTilt, offsetX: side * baseSpacing, offsetY: baseY)
        case .wide:
            return EyeSpec(width: baseW * 1.32, height: baseH * 1.08, tilt: defaultTilt * 0.4, offsetX: side * baseSpacing * 1.08, offsetY: baseY)
        case .round:
            let d = baseW * 1.28
            return EyeSpec(width: d, height: d, tilt: 0, offsetX: side * baseSpacing * 1.04, offsetY: baseY)
        case .dots:
            let d = baseW * 0.78
            return EyeSpec(width: d, height: d, tilt: 0, offsetX: side * baseSpacing * 0.96, offsetY: baseY)
        case .sleepy:
            return EyeSpec(width: baseW * 1.42, height: baseW * 0.72, tilt: 0, offsetX: side * baseSpacing * 1.08, offsetY: baseY + unit * 0.015, canBlink: false)
        case .focused:
            // Subtle inward slant (determined expression).
            return EyeSpec(width: baseW * 1.28, height: baseW * 0.76, tilt: -side * 0.34, offsetX: side * baseSpacing * 1.05, offsetY: baseY, canBlink: false)
        case .tilted:
            // Playful outward-leaning ovals.
            return EyeSpec(width: baseW * 1.02, height: baseH * 0.88, tilt: side * 0.32, offsetX: side * baseSpacing * 1.06, offsetY: baseY)
        case .curious:
            // Asymmetric personality: one tall pill and one petite raised bead.
            if side < 0 {
                return EyeSpec(width: baseW * 1.12, height: baseH * 1.02, tilt: -0.1, offsetX: side * baseSpacing * 1.02, offsetY: baseY)
            }
            let small = baseW * 0.84
            return EyeSpec(width: small, height: small * 1.12, tilt: 0.1, offsetX: side * baseSpacing * 1.02, offsetY: baseY - unit * 0.025)
        case .wink:
            if side < 0 {
                return EyeSpec(width: baseW * 1.04, height: baseH * 0.96, tilt: -0.08, offsetX: side * baseSpacing * 1.02, offsetY: baseY)
            }
            return EyeSpec(width: baseW * 1.05, height: baseH * 0.85, tilt: 0, offsetX: side * baseSpacing * 1.12, offsetY: baseY + unit * 0.01, isArc: true, canBlink: false)
        case .cheerful:
            return EyeSpec(width: baseW, height: baseH, tilt: 0, offsetX: side * baseSpacing * 1.18, offsetY: 0, isArc: true, canBlink: false)
        case .calm:
            return EyeSpec(width: baseW * 1.48, height: baseW * 0.52, tilt: 0, offsetX: side * baseSpacing * 1.12, offsetY: baseY + unit * 0.01, canBlink: false)
        case .side:
            // Playful glance toward the upper-right.
            return EyeSpec(width: baseW * 0.96, height: baseH * 0.92, tilt: 0.12, offsetX: side * baseSpacing * 0.84 + unit * 0.075, offsetY: baseY - unit * 0.025)
        }
    }

    /// `spacing` is half the distance between the eyes, as a share of the size; `scale` grows them.
    /// `tilt` leans both eyes, in radians: each teammate has its own.
    static func drawFace(
        _ face: Face, center: CGPoint, unit: CGFloat, spacing share: CGFloat = 0.15, scale: CGFloat = 1,
        tilt: CGFloat = 0, style: EyeStyle = .classic, finish: AvatarFinish = .plush,
        context: inout GraphicsContext
    ) {
        if finish == .plush {
            drawBlushes(center: center, unit: unit, share: share, context: &context)
        }
        let (baseWidth, _, spacing) = eyeMetrics(unit: unit, share: share, scale: scale)
        // Looking around shifts both a little within the face.
        let shift = CGPoint(x: face.look.x * unit * 0.085, y: face.look.y * unit * 0.07)

        if face.happy || style == .cheerful {
            // Two upturned arcs, like eyes squeezed shut in a smile.
            for side in [-1.0, 1.0] {
                let middle = CGPoint(x: center.x + side * spacing * 1.2 + shift.x * 0.4, y: center.y + shift.y * 0.4)
                drawArcEye(at: middle, width: baseWidth, unit: unit, finish: finish, context: &context)
            }
            return
        }

        let openness = face.openness * (face.worried ? 0.7 : 1)
        for side in [-1.0, 1.0] {
            let spec = eyeSpec(style: style, side: side, unit: unit, share: share, scale: scale, defaultTilt: tilt)
            let eyeCenter = CGPoint(x: center.x + spec.offsetX + shift.x, y: center.y + spec.offsetY + shift.y)
            if spec.isArc {
                drawArcEye(at: eyeCenter, width: spec.width, unit: unit, finish: finish, context: &context)
            } else {
                let height = spec.canBlink ? max(min(spec.width, spec.height), spec.height * openness) : spec.height
                drawBead(
                    at: eyeCenter, width: spec.width, height: height, tilt: spec.tilt,
                    unit: unit, finish: finish, context: &context
                )
            }
        }
    }

    static let eyeInk = Color(red: 0.97, green: 0.94, blue: 0.87)
    static let eyeSocket = Color.black.opacity(0.22)

    /// One upturned happy eye arc, used for `.happy`, `.cheerful`, and the winking eye of `.wink`.
    static func drawArcEye(
        at middle: CGPoint, width: CGFloat, unit: CGFloat, finish: AvatarFinish = .plush, context: inout GraphicsContext
    ) {
        var arc = Path()
        arc.move(to: CGPoint(x: middle.x - width * 0.7, y: middle.y + width * 0.35))
        arc.addQuadCurve(
            to: CGPoint(x: middle.x + width * 0.7, y: middle.y + width * 0.35),
            control: CGPoint(x: middle.x, y: middle.y - width * 1.1)
        )
        if finish == .plush {
            context.stroke(arc.offsetBy(dx: 0, dy: unit * 0.012), with: .color(eyeSocket), style: StrokeStyle(lineWidth: width * 0.75, lineCap: .round))
            context.stroke(arc, with: .color(eyeInk), style: StrokeStyle(lineWidth: width * 0.65, lineCap: .round))
        } else {
            context.stroke(arc, with: .color(.white), style: StrokeStyle(lineWidth: width * 0.65, lineCap: .round))
        }
    }

    /// The eyes' width, open height and distance from the middle, for a face `unit` wide: shared
    /// by the drawn face and the moving one, so they never disagree.
    static func eyeMetrics(unit: CGFloat, share: CGFloat, scale: CGFloat) -> (width: CGFloat, height: CGFloat, spacing: CGFloat) {
        (unit * 0.105 * scale, unit * 0.215 * scale, unit * share * 0.82)
    }

    /// Two soft blushes under the eyes, warm and faint: they stay put while the eyes move.
    static func drawBlushes(center: CGPoint, unit: CGFloat, share: CGFloat, context: inout GraphicsContext) {
        guard unit >= 24 else { return }
        let blush = CGSize(width: unit * 0.13, height: unit * 0.06)
        for side in [-1.0, 1.0] {
            let middle = CGPoint(x: center.x + side * unit * share * 1.55, y: center.y + unit * 0.1)
            context.fill(
                Path(ellipseIn: CGRect(x: middle.x - blush.width / 2, y: middle.y - blush.height / 2, width: blush.width, height: blush.height)),
                with: .color(Color(red: 1, green: 0.42, blue: 0.5).opacity(0.16))
            )
        }
    }

    /// One eye: a warm cream bead with shadow, rim, and double catchlight in `.plush`, or a crisp
    /// white rounded pill in `.flat`.
    static func drawBead(
        at center: CGPoint, width: CGFloat, height: CGFloat, tilt: CGFloat, unit: CGFloat,
        finish: AvatarFinish = .plush, context: inout GraphicsContext
    ) {
        let lean = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: tilt)
        let local = CGRect(x: -width / 2, y: -height / 2, width: width, height: height)
        let corner = min(width, height) / 2
        let pill = Path(roundedRect: local, cornerRadius: corner, style: .continuous).applying(lean)

        if finish == .flat {
            context.fill(pill, with: .color(.white))
            return
        }

        // Set into the fur: a soft shadow under the eye, straight down whatever the lean.
        context.drawLayer { layer in
            if unit >= 24 { layer.addFilter(.blur(radius: unit * 0.008)) }
            layer.fill(pill.offsetBy(dx: unit * 0.004, dy: unit * 0.018), with: .color(eyeSocket))
        }
        // The bead: bright where the light lands, a warmer shade underneath.
        let top = CGPoint(x: 0, y: local.minY).applying(lean)
        let bottom = CGPoint(x: 0, y: local.maxY).applying(lean)
        context.fill(pill, with: .linearGradient(
            Gradient(stops: [
                .init(color: eyeInk, location: 0),
                .init(color: eyeInk, location: 0.45),
                .init(color: Color(red: 0.84, green: 0.79, blue: 0.7), location: 1),
            ]),
            startPoint: top, endPoint: bottom
        ))
        guard unit >= 20 else { return }
        context.stroke(pill, with: .color(Color(red: 0.55, green: 0.5, blue: 0.44).opacity(0.35)), lineWidth: max(0.4, unit * 0.004))
        // The spark: a small bright oval near the top, toward the light, gone while blinking.
        if height > width * 1.35 {
            let spark = CGRect(x: -width * 0.28, y: local.minY + width * 0.18, width: width * 0.32, height: width * 0.42)
            context.fill(Path(ellipseIn: spark).applying(lean), with: .color(.white.opacity(0.95)))
            // Secondary lower-right bounce spark on larger faces so bead eyes look subtly glassy.
            if unit >= 32 {
                let bounce = CGRect(x: width * 0.06, y: local.maxY - width * 0.42, width: width * 0.18, height: width * 0.2)
                context.fill(Path(ellipseIn: bounce).applying(lean), with: .color(.white.opacity(0.55)))
            }
        }
    }
}

/// A room's face. Up to three members huddle together; four sit in a square; more show three and
/// how many others. Whoever has the floor looks busy.
struct RoomAvatar: View {
    let members: [Agent]
    var size: CGFloat = 36
    var speakerIDs: [UUID] = []

    var body: some View {
        Group {
            if members.count >= 4 {
                grid
            } else {
                huddle
            }
        }
        // A room's face is decoration; only the teammate with the floor (or the pointer on a face)
        // needs to move. A stack of four animated faces is what kept the window redrawing.
        .environment(\.avatarsStill, true)
        .frame(width: size, height: size, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    /// Two by two; past four, the last place counts the rest.
    private var grid: some View {
        // A touch over half, overlapping, so four faces read as a group and stay large.
        let unit = size * 0.54
        let overlap = unit * 2 - size
        let shown = members.count == 4 ? members : Array(members.prefix(3))
        return VStack(spacing: -overlap) {
            ForEach(0..<2, id: \.self) { row in
                HStack(spacing: -overlap) {
                    ForEach(0..<2, id: \.self) { column in
                        let index = row * 2 + column
                        if index < shown.count {
                            AgentAvatar(agent: shown[index], size: unit, mood: speakerIDs.contains(shown[index].id) ? .working : .idle)
                        } else {
                            Text("+\(members.count - 3)")
                                .font(.system(size: max(8, unit * 0.42), weight: .semibold).monospacedDigit())
                                .foregroundStyle(Theme.secondary)
                                .frame(width: unit * 0.84, height: unit * 0.84)
                                .background(Theme.raised, in: Circle())
                                .frame(width: unit, height: unit)
                        }
                    }
                }
            }
        }
    }

    private var huddle: some View {
        let shown = members
        let unit = shown.count >= 3 ? size * 0.6 : size * 0.66
        // Back row first, so the last one drawn sits in front.
        let spots: [CGPoint] = switch shown.count {
        case 0, 1: [CGPoint(x: (size - unit) / 2, y: (size - unit) / 2)]
        case 2: [CGPoint(x: 0, y: 0), CGPoint(x: size - unit, y: size - unit)]
        default: [CGPoint(x: 0, y: size * 0.04), CGPoint(x: size - unit, y: 0), CGPoint(x: (size - unit) / 2, y: size - unit)]
        }
        return ZStack(alignment: .topLeading) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, member in
                AgentAvatar(agent: member, size: unit, mood: speakerIDs.contains(member.id) ? .working : .idle)
                    .offset(x: spots[min(index, spots.count - 1)].x, y: spots[min(index, spots.count - 1)].y)
            }
        }
    }
}

/// The person using the app, bottom of the sidebar.
/// The person at the foot of the sidebar: their face centred in the column the teammates' faces
/// use, and their name where the teammates' names start, so the two lists read as one.
struct UserBadge: View {
    let name: String

    var body: some View {
        HStack(spacing: 11) {
            Initials(name: name, size: 32)
                .frame(width: 42)
            Text(name)
                .font(Theme.rowTitle)
                .foregroundStyle(Theme.text)
                .lineLimit(1)
        }
    }
}

private extension Int {
    func clamped(to range: ClosedRange<Int>) -> Int { Swift.min(Swift.max(self, range.lowerBound), range.upperBound) }
}

private extension Path {
    func offsetBy(dx: CGFloat, dy: CGFloat) -> Path { applying(CGAffineTransform(translationX: dx, y: dy)) }
}

/// How an avatar turns its eyes to the pointer anywhere in its block: all the way once the
/// pointer is a body's width away, centered when it sits on the avatar.
enum PointerGaze {
    static func look(from frame: CGRect, at pointer: CGPoint) -> (look: CGPoint, weight: CGFloat) {
        let dx = pointer.x - frame.midX, dy = pointer.y - frame.midY
        let distance = (dx * dx + dy * dy).squareRoot()
        guard distance > 0 else { return (.zero, 1) }
        let pull = min(1, distance / max(frame.width * 0.8, 1))
        return (CGPoint(x: dx / distance * pull, y: dy / distance * pull), 1)
    }
}

/// Eases the eyes toward a target like a damped spring: quick to start, soft to settle, and the same
/// whether the pointer arrives, leaves or the teammate starts working.
final class EyeMotion {
    private var current: CGPoint?
    private var last: Date?
    /// Higher is snappier. About a fifth of a second to close most of the gap.
    private let rate: Double = 9

    func ease(toward target: CGPoint, at date: Date) -> CGPoint {
        guard let current, let last else {
            self.current = target
            self.last = date
            return target
        }
        // A long pause (the window was hidden) must not turn into a jump either.
        let elapsed = min(max(date.timeIntervalSince(last), 0), 0.1)
        let blend = 1 - exp(-rate * elapsed)
        let next = CGPoint(x: current.x + (target.x - current.x) * blend, y: current.y + (target.y - current.y) * blend)
        self.current = next
        self.last = date
        return next
    }
}
