import CoreGraphics
import Foundation
import ImageIO
@testable import MusterCore
import Testing
import UniformTypeIdentifiers

@MainActor
@Suite("Pictures")
struct PictureTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var store: StateStore { StateStore(fileURL: directory.appendingPathComponent("state.json")) }

    /// A plain PNG of the given size, as a screenshot would be.
    static func png(width: Int, height: Int) -> Data {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    func crew(_ scripts: [String: ScriptedProvider]) throws -> (AppModel, [String: UUID]) {
        var state = AppState.demo()
        state.conversations = []
        try store.save(state)
        let model = AppModel.offline(store: store, secrets: MemorySecrets.keyed) { config, _ in scripts[config.name] ?? ScriptedProvider(text: "ok") }
        return (model, Dictionary(uniqueKeysWithValues: model.agents.map { ($0.name, $0.id) }))
    }

    @Test func aLargePictureIsMadeSmallEnoughToSend() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("big.png")
        try Self.png(width: 3000, height: 2000).write(to: file)

        let image = try #require(PictureData.prepare(file))
        let source = try #require(CGImageSourceCreateWithData(image.data as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(image.mediaType == "image/jpeg")
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == PictureData.maxSide)
    }

    @Test func aBrainThatSeesGetsThePictureEvenWithoutWords() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let lead = ScriptedProvider(text: "Nice sign.")
        let (model, ids) = try crew(["Anthropic": lead])
        let leadID = try #require(ids["Lead"])
        let picture = try model.importPastedImage(Self.png(width: 40, height: 20), for: leadID)

        model.send("", to: leadID, references: [picture])
        await model.waitForReply(leadID)

        let turn = try #require(lead.received.first?.turns.last)
        #expect(turn.images.count == 1)
        #expect(turn.content?.contains("[Picture attached:") == true)
        let json = try #require(String(data: JSONEncoder().encode(turn), encoding: .utf8))
        #expect(json.contains(#""type":"image_url""#) && json.contains("data:image\\/jpeg;base64,"))
    }

    @Test func aBrainThatCannotSeeIsToldThePictureIsThere() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let markets = ScriptedProvider(text: "What does it show?")
        let (model, ids) = try crew(["DeepSeek": markets])
        let marketsID = try #require(ids["Markets"])
        let picture = try model.importPastedImage(Self.png(width: 40, height: 20), for: marketsID)

        model.send("what do you make of this chart?", to: marketsID, references: [picture])
        await model.waitForReply(marketsID)

        let turn = try #require(markets.received.first?.turns.last)
        #expect(turn.images.isEmpty)
        #expect(turn.content?.contains("This brain cannot see pictures") == true)
    }

    @Test func onlyTheLatestPicturesAreShown() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, ids) = try crew([:])
        let leadID = try #require(ids["Lead"])
        var turns: [ChatTurn] = []
        for _ in 0..<5 {
            var turn = ChatTurn(role: .user, content: "look")
            turn.pictures = [try model.importPastedImage(Self.png(width: 10, height: 10), for: leadID)]
            turns.append(turn)
        }
        model.showPictures(in: &turns, to: try #require(model.provider(model.agent(leadID)!.providerID)))
        #expect(turns.map(\.images.count) == [0, 0, 1, 1, 1])
        #expect(turns[0].content?.contains("no longer shown") == true)
    }

    @Test func theChatGPTPlanGetsInputImages() throws {
        var turn = ChatTurn(role: .user, content: "what is this?")
        turn.images = [TurnImage(mediaType: "image/jpeg", data: Data([1, 2, 3]))]
        let body = try ChatGPTPlan.responsesBody(model: "gpt-5", turns: [turn])
        let text = try #require(String(data: body, encoding: .utf8))
        #expect(text.contains(#""type":"input_image""#) && text.contains(#""type":"input_text""#))
    }

    @Test func claudeCodeTakesPicturesAsOneJSONMessage() throws {
        let image = TurnImage(mediaType: "image/jpeg", data: Data([1, 2, 3]))
        let input = LocalBrain.claudeCode.standardInput(prompt: "what is this?", images: [image])
        let line = try #require(try JSONSerialization.jsonObject(with: input) as? [String: Any])
        let content = try #require((line["message"] as? [String: Any])?["content"] as? [[String: Any]])
        #expect(line["type"] as? String == "user")
        #expect(content.map { $0["type"] as? String } == ["text", "image"])
        #expect(LocalBrain.claudeCode.arguments(model: "", system: nil, prompt: "", inlinePictures: true).contains("stream-json"))
        let files = LocalBrain.openCode.arguments(model: "", system: nil, prompt: "hi", files: [URL(fileURLWithPath: "/tmp/a.jpg")])
        #expect(files.suffix(3) == ["hi", "-f", "/tmp/a.jpg"])
    }
}
