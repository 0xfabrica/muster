import AppKit
import MusterCore
import QuartzCore

/// True 3D Core Animation choreography for Muster's 12 avatar characters (ADR 0050).
/// Uses `CATransformLayer` with perspective (`m34`), progressive extruded side walls, and Z-depth
/// eyes. Every transition starts from the current pose (never a frame-1 jump) so touching or
/// hovering an avatar feels calm, physical, and buttery smooth.
enum CharacterMotion {
    enum Flavor: Equatable {
        /// Radial shapes (star, bloom, clover): subtle 3D coin-turn glance & gentle turn while working.
        case radial(turnPeriod: Double)
        /// Buoyant shapes (ghost, cloud): soft weightless 3D levitation.
        case buoyant(floatY: Double, period: Double)
        /// Perky shapes (bunny): calm rest with gentle 3D upward glance and buoyant working hop.
        case perky(hopHeight: Double)
        /// Curious shapes (cat): attentive 3D head-cock (yaw + subtle roll) with calm holds.
        case curious
        /// Grounded shapes (bear, arch): warm, weighty 3D nods and deliberate head turns.
        case grounded
        /// Elastic shapes (drop, pebble, sprout): soft organic 3D lean-and-settle.
        case elastic
    }

    struct Profile: Equatable {
        let flavor: Flavor
        /// Max 3D yaw (rotation around Y axis, radians) when turning toward the pointer.
        let maxYaw: Double
        /// Max 3D pitch (rotation around X axis, radians) when looking up/down toward the pointer.
        let maxPitch: Double
        /// Subtle 3D roll (rotation around Z axis, radians) coupled to horizontal pointer gaze.
        let coupledRoll: Double
        /// 3D thickness ratio (relative to avatar size) for the extruded back shell & floating eyes.
        let depthRatio: Double
        /// Subtle 3D greeting gesture on explicit tap/pat (starts and ends at 0 — never snaps).
        let tapYaw: Double
        let tapPitch: Double
        let tapRoll: Double
        let tapLift: Double
    }

    static func profile(for look: Look) -> Profile {
        switch look {
        case .star:
            Profile(flavor: .radial(turnPeriod: 8.0), maxYaw: 0.36, maxPitch: 0.24, coupledRoll: 0.055,
                    depthRatio: 0.13, tapYaw: 0.28, tapPitch: 0.10, tapRoll: 0.10, tapLift: 0.03)
        case .bloom:
            Profile(flavor: .radial(turnPeriod: 11.5), maxYaw: 0.34, maxPitch: 0.22, coupledRoll: 0.045,
                    depthRatio: 0.13, tapYaw: 0.24, tapPitch: 0.10, tapRoll: 0.08, tapLift: 0.025)
        case .clover:
            Profile(flavor: .radial(turnPeriod: 9.5), maxYaw: 0.34, maxPitch: 0.22, coupledRoll: 0.05,
                    depthRatio: 0.13, tapYaw: -0.26, tapPitch: 0.10, tapRoll: -0.09, tapLift: 0.025)
        case .ghost:
            Profile(flavor: .buoyant(floatY: 0.03, period: 5.0), maxYaw: 0.36, maxPitch: 0.26, coupledRoll: 0.04,
                    depthRatio: 0.14, tapYaw: 0.16, tapPitch: 0.12, tapRoll: -0.04, tapLift: 0.06)
        case .cloud:
            Profile(flavor: .buoyant(floatY: 0.02, period: 6.0), maxYaw: 0.32, maxPitch: 0.22, coupledRoll: 0.035,
                    depthRatio: 0.14, tapYaw: -0.16, tapPitch: 0.10, tapRoll: 0.04, tapLift: 0.04)
        case .bunny:
            Profile(flavor: .perky(hopHeight: 0.045), maxYaw: 0.36, maxPitch: 0.28, coupledRoll: 0.05,
                    depthRatio: 0.13, tapYaw: 0.14, tapPitch: 0.18, tapRoll: -0.05, tapLift: 0.065)
        case .cat:
            Profile(flavor: .curious, maxYaw: 0.38, maxPitch: 0.26, coupledRoll: 0.075,
                    depthRatio: 0.13, tapYaw: 0.22, tapPitch: 0.08, tapRoll: -0.11, tapLift: 0.025)
        case .bear:
            Profile(flavor: .grounded, maxYaw: 0.32, maxPitch: 0.22, coupledRoll: 0.035,
                    depthRatio: 0.15, tapYaw: 0.12, tapPitch: -0.18, tapRoll: 0.04, tapLift: 0.015)
        case .drop:
            Profile(flavor: .elastic, maxYaw: 0.35, maxPitch: 0.24, coupledRoll: 0.045,
                    depthRatio: 0.14, tapYaw: 0.20, tapPitch: 0.12, tapRoll: 0.06, tapLift: 0.035)
        case .sprout:
            Profile(flavor: .elastic, maxYaw: 0.35, maxPitch: 0.24, coupledRoll: 0.06,
                    depthRatio: 0.13, tapYaw: -0.18, tapPitch: 0.12, tapRoll: 0.08, tapLift: 0.03)
        case .pebble:
            Profile(flavor: .elastic, maxYaw: 0.35, maxPitch: 0.22, coupledRoll: 0.045,
                    depthRatio: 0.15, tapYaw: -0.22, tapPitch: 0.10, tapRoll: -0.06, tapLift: 0.025)
        case .arch:
            Profile(flavor: .grounded, maxYaw: 0.32, maxPitch: 0.22, coupledRoll: 0.035,
                    depthRatio: 0.15, tapYaw: 0.14, tapPitch: -0.16, tapRoll: -0.04, tapLift: 0.02)
        }
    }

    static let motionKeys = ["char.3d.ry", "char.3d.rx", "char.3d.rz", "char.3d.ty", "char.3d.tz"]

    /// Builds a smooth 3D head-turn transform toward `(x, y)` in `-1...1`, with a subtle attentive
    /// lift (`+2.5%` scale) when directly hovered so it never flinches or jolts.
    static func headTurnTransform(look: Look, toward: CGPoint, weight: CGFloat, hovered: Bool) -> CATransform3D {
        let p = profile(for: look)
        let w = Double(weight)
        let yaw = Double(toward.x) * p.maxYaw * w
        let pitch = -Double(toward.y) * p.maxPitch * w
        let roll = Double(toward.x) * p.coupledRoll * w
        let lift: CGFloat = hovered ? 1.028 : 1.0
        var t = CATransform3DIdentity
        if hovered { t = CATransform3DTranslate(t, 0, 0, 2.5) }
        t = CATransform3DRotate(t, yaw, 0, 1, 0)
        t = CATransform3DRotate(t, pitch, 1, 0, 0)
        t = CATransform3DRotate(t, roll, 0, 0, 1)
        if lift != 1.0 { t = CATransform3DScale(t, lift, lift, 1) }
        return t
    }

    /// Smoothly settles `motionLayer` back to neutral from its current presentation pose (no snap).
    static func settleAmbient(motionLayer: CALayer, animated: Bool) {
        let current = motionLayer.presentation()?.transform ?? motionLayer.transform
        for key in motionKeys { motionLayer.removeAnimation(forKey: key) }
        if animated && !CATransform3DEqualToTransform(current, CATransform3DIdentity) {
            let settle = CABasicAnimation(keyPath: "transform")
            settle.fromValue = current
            settle.toValue = CATransform3DIdentity
            settle.duration = 0.32
            settle.timingFunction = CAMediaTimingFunction(name: .easeOut)
            motionLayer.transform = CATransform3DIdentity
            motionLayer.add(settle, forKey: "char.3d.settle")
        } else {
            motionLayer.removeAnimation(forKey: "char.3d.settle")
            motionLayer.transform = CATransform3DIdentity
        }
    }

    /// Calm, natural 3D presence: composed at rest with occasional soft 3D glances, and expressive
    /// 3D thinking motion when working. Never runs while the pointer is actively pulling the gaze.
    static func applyAmbient(
        look: Look,
        mood: AgentAvatar.Mood,
        size: CGFloat,
        phase: Double,
        now: CFTimeInterval,
        motionLayer: CALayer
    ) {
        motionLayer.removeAnimation(forKey: "char.3d.settle")
        for key in motionKeys { motionLayer.removeAnimation(forKey: key) }
        let p = profile(for: look)
        let working = mood == .working
        let happy = mood == .happy
        let ease = CAMediaTimingFunction(name: .easeInEaseOut)
        // Cap Core Animation frame rate so ProMotion 120Hz screens never burn 4× WindowServer GPU on calm motion.
        let frameRate = working || happy
            ? CAFrameRateRange(minimum: 30, maximum: 60, preferred: 45)
            : CAFrameRateRange(minimum: 15, maximum: 30, preferred: 24)

        func keyframe(_ keyPath: String, key: String, values: [Double], times: [NSNumber], duration: Double) {
            let anim = CAKeyframeAnimation(keyPath: keyPath)
            anim.values = values
            anim.keyTimes = times
            anim.duration = duration
            anim.timingFunctions = Array(repeating: ease, count: max(1, values.count - 1))
            anim.repeatCount = .infinity
            anim.beginTime = now - phase.truncatingRemainder(dividingBy: duration)
            anim.preferredFrameRateRange = frameRate
            motionLayer.add(anim, forKey: key)
        }

        if working {
            let dur: Double = switch p.flavor {
            case let .radial(turnPeriod): turnPeriod * 0.55
            case .buoyant: 2.8
            case .perky: 2.4
            case .curious: 3.0
            case .grounded: 3.2
            case .elastic: 2.8
            }
            keyframe("transform.rotation.y", key: "char.3d.ry",
                     values: [-0.24, 0.24, -0.24], times: [0, 0.5, 1], duration: dur)
            keyframe("transform.rotation.x", key: "char.3d.rx",
                     values: [0.12, 0.03, 0.14, 0.12], times: [0, 0.35, 0.72, 1], duration: dur * 1.15)
            switch p.flavor {
            case .radial:
                keyframe("transform.rotation.z", key: "char.3d.rz",
                         values: [-0.055, 0.055, -0.055], times: [0, 0.5, 1], duration: dur)
            case let .buoyant(floatY, _):
                let h = Double(size) * floatY * 1.2
                keyframe("transform.translation.y", key: "char.3d.ty",
                         values: [-h, h * 0.5, -h], times: [0, 0.5, 1], duration: dur * 0.9)
            case let .perky(hopHeight):
                let h = Double(size) * hopHeight * 1.0
                keyframe("transform.translation.y", key: "char.3d.ty",
                         values: [0, -h, 0, 0], times: [0, 0.24, 0.48, 1], duration: dur * 0.8)
            case .curious:
                keyframe("transform.rotation.z", key: "char.3d.rz",
                         values: [-0.08, 0.075, -0.08], times: [0, 0.5, 1], duration: dur)
            case .grounded, .elastic:
                keyframe("transform.translation.z", key: "char.3d.tz",
                         values: [0, 2.5, 0], times: [0, 0.5, 1], duration: dur)
            }
            return
        }

        if happy {
            let h = Double(size) * 0.045
            keyframe("transform.translation.y", key: "char.3d.ty",
                     values: [0, -h, 0, -h * 0.35, 0], times: [0, 0.25, 0.5, 0.75, 1], duration: 1.1)
            keyframe("transform.rotation.y", key: "char.3d.ry",
                     values: [0, 0.16, -0.16, 0], times: [0, 0.33, 0.66, 1], duration: 1.1)
            return
        }

        // Calm idle: mostly composed and grounded, with a gentle 3D glance every ~9 seconds.
        let cycle = 9.2
        switch p.flavor {
        case .radial:
            keyframe("transform.rotation.y", key: "char.3d.ry",
                     values: [0, 0, 0.15, 0.14, 0, 0, -0.14, 0],
                     times: [0, 0.26, 0.38, 0.50, 0.62, 0.78, 0.90, 1], duration: cycle)
            keyframe("transform.rotation.x", key: "char.3d.rx",
                     values: [0, 0, 0.07, 0.06, 0, 0, -0.05, 0],
                     times: [0, 0.26, 0.38, 0.50, 0.62, 0.78, 0.90, 1], duration: cycle)

        case let .buoyant(floatY, period):
            let h = Double(size) * floatY * 0.65
            keyframe("transform.translation.y", key: "char.3d.ty",
                     values: [0, -h, 0, h * 0.4, 0], times: [0, 0.28, 0.55, 0.80, 1], duration: period)
            keyframe("transform.rotation.y", key: "char.3d.ry",
                     values: [0, 0, 0.13, 0.12, 0, 0], times: [0, 0.32, 0.46, 0.62, 0.78, 1], duration: cycle)

        case let .perky(hopHeight):
            let h = Double(size) * hopHeight * 0.55
            keyframe("transform.rotation.y", key: "char.3d.ry",
                     values: [0, 0, 0.14, 0.14, 0, 0], times: [0, 0.34, 0.46, 0.60, 0.72, 1], duration: cycle)
            keyframe("transform.translation.y", key: "char.3d.ty",
                     values: [0, 0, -h, 0, 0], times: [0, 0.76, 0.82, 0.88, 1], duration: cycle)

        case .curious:
            keyframe("transform.rotation.y", key: "char.3d.ry",
                     values: [0, 0, 0.16, 0.15, 0, 0, -0.15, 0],
                     times: [0, 0.28, 0.40, 0.54, 0.66, 0.78, 0.90, 1], duration: cycle)
            keyframe("transform.rotation.z", key: "char.3d.rz",
                     values: [0, 0, -0.07, -0.07, 0, 0, 0.06, 0],
                     times: [0, 0.28, 0.40, 0.54, 0.66, 0.78, 0.90, 1], duration: cycle)

        case .grounded:
            keyframe("transform.rotation.y", key: "char.3d.ry",
                     values: [0, 0, 0.12, 0.11, 0, 0], times: [0, 0.36, 0.50, 0.64, 0.78, 1], duration: cycle * 1.1)
            keyframe("transform.rotation.x", key: "char.3d.rx",
                     values: [0, 0, -0.06, 0, 0], times: [0, 0.36, 0.48, 0.62, 1], duration: cycle * 1.1)

        case .elastic:
            keyframe("transform.rotation.y", key: "char.3d.ry",
                     values: [0, 0, -0.14, -0.13, 0, 0, 0.13, 0],
                     times: [0, 0.28, 0.40, 0.54, 0.66, 0.80, 0.92, 1], duration: cycle)
            keyframe("transform.rotation.x", key: "char.3d.rx",
                     values: [0, 0, 0.06, 0.06, 0, 0], times: [0, 0.28, 0.40, 0.54, 0.68, 1], duration: cycle)
        }
    }

    /// Subtle, continuous 0 -> peak -> 0 3D greeting gesture on explicit tap/pat (never jumps on frame 1).
    static func playTapGesture(look: Look, size: CGFloat, motionLayer: CALayer) {
        let p = profile(for: look)
        let k = size < 30 ? 0.6 : 1.0
        let ease = CAMediaTimingFunction(name: .easeInEaseOut)

        func wave(_ keyPath: String, key: String, peak: Double, duration: Double = 0.52) {
            guard abs(peak) > 0.0001 else { return }
            let anim = CAKeyframeAnimation(keyPath: keyPath)
            anim.values = [0.0, peak, -peak * 0.18, 0.0]
            anim.keyTimes = [0, 0.36, 0.74, 1]
            anim.duration = duration
            anim.timingFunctions = [ease, ease, ease]
            anim.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            motionLayer.add(anim, forKey: key)
        }

        wave("transform.rotation.y", key: "react.3d.ry", peak: p.tapYaw * k)
        wave("transform.rotation.x", key: "react.3d.rx", peak: p.tapPitch * k)
        wave("transform.rotation.z", key: "react.3d.rz", peak: p.tapRoll * k)
        wave("transform.translation.y", key: "react.3d.ty", peak: -Double(size) * p.tapLift * k)
        wave("transform.translation.z", key: "react.3d.tz", peak: 3.5 * k)
    }
}
