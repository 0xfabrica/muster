import Foundation
import MusterCore
import Testing

@Suite("Imported characters")
struct CustomLookTests {
    typealias P = SVGPath.Point

    @Test func absoluteAndRelativeCommandsMeetTheSamePoints() throws {
        #expect(try SVGPath.parse("M20 20 H80 V80 H20 Z") == [.move(P(20, 20)), .line(P(80, 20)), .line(P(80, 80)), .line(P(20, 80)), .close])
        #expect(try SVGPath.parse("m20,20h60v60h-60z") == [.move(P(20, 20)), .line(P(80, 20)), .line(P(80, 80)), .line(P(20, 80)), .close])
        // Pairs after a move are lines, and numbers may run together.
        #expect(try SVGPath.parse("M10-5 20.5.5") == [.move(P(10, -5)), .line(P(20.5, 0.5))])
    }

    @Test func curvesAndArcsBecomeCubicsThatLandOnTheirEnds() throws {
        let commands = try SVGPath.parse("M10 50 Q50 0 90 50 T90 90 A40 40 0 0 1 10 50 Z")
        guard case let .cubic(_, _, end) = commands[1] else { Issue.record("quad"); return }
        #expect(end == P(90, 50))
        let arcEnd = commands.dropLast().last
        guard case let .cubic(_, _, last)? = arcEnd else { Issue.record("arc"); return }
        #expect(abs(last.x - 10) < 0.001 && abs(last.y - 50) < 0.001)
        // Flags may run together.
        #expect(throws: Never.self) { try SVGPath.parse("M0 0a10 10 0 0110 10z") }
    }

    @Test func nonsenseIsRefusedWithAReason() {
        #expect(throws: CustomLookError.self) { try SVGPath.parse("L10 10") }
        #expect(throws: CustomLookError.self) { try SVGPath.parse("M0 0 Z 5 5") }
        #expect(throws: CustomLookError.self) { try SVGPath.parse("M0 0 X 5 5") }
    }

    @Test func builtInCharactersDefaultToFlatAndHonorSavedChoices() throws {
        var agent = Agent(name: "Mira", providerID: UUID(), model: "", tint: .iris)
        for look in Look.allCases {
            agent.look = look
            #expect(agent.resolvedFinish == .flat)
        }
        agent.avatarFinish = .plush
        agent.eyeStyle = .curious
        let saved = try JSONEncoder().encode(agent)
        let restored = try JSONDecoder().decode(Agent.self, from: saved)
        #expect(restored.resolvedFinish == .plush)
        #expect(restored.resolvedEyeStyle == .curious)

        agent.avatarFinish = nil
        agent.customLook = CustomLook(name: "Box", path: "M20 20 H80 V80 H20 Z")
        #expect(agent.resolvedFinish == .plush)
        agent.avatarFinish = .flat
        #expect(agent.resolvedFinish == .flat)
    }

    @Test func theOpenAvatarFormatIsRead() throws {
        let json = #"{"version":1,"id":"box","name":"Box","body":{"path":"M20 20 H80 V80 H20 Z"},"eyes":{"x":50,"y":46,"spacing":15,"scale":1}}"#
        let look = try CustomLook.read(Data(json.utf8))
        #expect(look == CustomLook(name: "Box", path: "M20 20 H80 V80 H20 Z"))
        #expect(throws: CustomLookError.unreadable) { try CustomLook.read(Data("{}".utf8)) }
        let wild = #"{"body":{"path":"M20 20 H80 V80 Z"},"eyes":{"x":500,"y":46}}"#
        #expect(throws: CustomLookError.eyes) { try CustomLook.read(Data(wild.utf8)) }
    }
}

@MainActor
@Suite("Imported characters travel", .serialized)
struct CustomLookSharingTests {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    @Test func anImportedShapeTravelsWithTheTeammate() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        func mac(_ name: String) -> AppModel {
            AppModel.offline(store: StateStore(fileURL: home.appendingPathComponent(name).appendingPathComponent("state.json")),
                     secrets: MemorySecrets.keyed, makeProvider: { _, _ in ScriptedProvider([]) })
        }
        let mine = mac("mine")
        var agent = mine.addAgent()
        agent.name = "Bell"
        agent.customLook = CustomLook(name: "Bell", path: "M50 8 C30 8 22 26 22 46 V70 L12 84 H88 L78 70 V46 C78 26 70 8 50 8 Z")
        mine.updateAgent(agent)
        let imported = try mac("theirs").importTeammate(mine.exportTeammate(agent.id))
        #expect(imported.agent.customLook == agent.customLook)
    }
}
