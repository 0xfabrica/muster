import AppKit
import MusterCore
import Testing
@testable import MusterUI

@MainActor
@Test func cachedEyesFollowPlacementWhenTheSameTeammateChangesShape() throws {
    var agent = Agent(name: "Mira", providerID: UUID(), model: "", tint: .iris, look: .bloom)
    func face() -> FacePainter {
        FacePainter(agent: agent, mood: .idle, gaze: .zero, still: true, eyes: EyeMotion())
    }
    let flower = try #require(FacePictures.happy(painter: face(), size: 38, scale: 2))
    agent.look = .bunny
    let bunny = try #require(FacePictures.happy(painter: face(), size: 38, scale: 2))
    #expect(flower !== bunny)

    agent.customLook = CustomLook(name: "Box", path: "M10 10 H90 V90 H10 Z")
    let original = try #require(FacePictures.stillFace(painter: face(), size: 38, scale: 2))
    agent.customLook?.eyeY = 60
    let shifted = try #require(FacePictures.stillFace(painter: face(), size: 38, scale: 2))
    #expect(original !== shifted)
}

@MainActor
@Test func everyCharacterLookAttachesDistinctCoreAnimationMotionAndStopsWhenStill() {
    for look in Look.allCases {
        let agent = Agent(name: look.rawValue.capitalized, providerID: UUID(), model: "", tint: .sky, look: look)
        let painter = FacePainter(agent: agent, mood: .working, gaze: nil, still: false, eyes: EyeMotion())
        let view = FaceView(frame: CGRect(x: 0, y: 0, width: 56, height: 56))
        let workingSpec = FaceSpec(
            agentID: agent.id, look: look, custom: nil,
            eyeStyle: .classic, finish: .flat, tint: .sky, size: 56,
            dark: true, mood: .working, gaze: nil, still: false,
            breathes: true, animatesBody: true,
            toward: CGPoint(x: 0.8, y: -0.3), weight: 1, hovered: false
        )
        view.show(workingSpec, painter: painter, breath: 2.4)
        let hasAmbient = !(view.motionLayer.animationKeys() ?? []).isEmpty
        #expect(hasAmbient, "Expected 3D Core Animation ambient motion for \(look.rawValue)")
        #expect(!CATransform3DIsIdentity(view.leanLayer.transform), "Expected 3D pointer head-turn for \(look.rawValue)")
        #expect((view.layer?.sublayerTransform.m34 ?? 0) < 0, "Expected 3D perspective camera on root layer")

        // Hovering an idle avatar settles ambient motion cleanly (no flinch/tremor) while keeping 3D lean.
        var hoveredIdle = workingSpec
        hoveredIdle.mood = .idle
        hoveredIdle.hovered = true
        view.show(hoveredIdle, painter: painter, breath: 2.4)
        #expect((view.motionLayer.animationKeys() ?? []).filter { $0.hasPrefix("char.3d.r") }.isEmpty)
        #expect(!CATransform3DIsIdentity(view.leanLayer.transform))

        // Explicit happy pat triggers a smooth 0->peak->0 3D gesture.
        var happy = hoveredIdle
        happy.mood = .happy
        view.show(happy, painter: painter, breath: 2.4)
        #expect(view.motionLayer.animation(forKey: "react.3d.ry") != nil)

        // Reduce motion / still clears every ambient animation and resets 3D head-turn.
        var stillSpec = happy
        stillSpec.still = true
        stillSpec.breathes = false
        stillSpec.animatesBody = false
        stillSpec.hovered = false
        stillSpec.toward = nil
        stillSpec.weight = 0
        view.show(stillSpec, painter: painter, breath: 2.4)
        #expect((view.motionLayer.animationKeys() ?? []).filter { $0.hasPrefix("char.") }.isEmpty)
        #expect(CATransform3DIsIdentity(view.leanLayer.transform))
    }
}

@MainActor
@Test func stationaryAvatarAllocatesZeroDepthLayersUntil3DActivates() {
    let agent = Agent(name: "Scout", providerID: UUID(), model: "", tint: .sky, look: .cloud)
    let painter = FacePainter(agent: agent, mood: .idle, gaze: nil, still: true, eyes: EyeMotion())
    let view = FaceView(frame: CGRect(x: 0, y: 0, width: 56, height: 56))
    let stillSpec = FaceSpec(
        agentID: agent.id, look: .cloud, custom: nil,
        eyeStyle: .classic, finish: .flat, tint: .sky, size: 56,
        dark: true, mood: .idle, gaze: nil, still: true,
        breathes: false, animatesBody: false,
        toward: nil, weight: 0, hovered: false
    )
    view.show(stillSpec, painter: painter, breath: 2.4)
    #expect(view.depthLayers.isEmpty)

    var activeSpec = stillSpec
    activeSpec.still = false
    activeSpec.animatesBody = true
    activeSpec.hovered = true
    view.show(activeSpec, painter: painter, breath: 2.4)
    #expect(view.depthLayers.count == 4)
    #expect(view.depthLayers.allSatisfy { !$0.isHidden })
}
