import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import MusterCore

@MainActor
@Suite("Making pictures")
struct ImageMakerTests {
    /// Records what would leave the Mac and answers with what the test says.
    final class Service: @unchecked Sendable {
        private let lock = NSLock()
        private var sent: [URLRequest] = []
        private let answer: String
        init(_ answer: String) { self.answer = answer }
        func fetch(_ request: URLRequest) async throws -> Data {
            lock.withLock { sent.append(request) }
            return Data(answer.utf8)
        }
        var requests: [URLRequest] { lock.withLock { sent } }
        func body(_ index: Int = 0) throws -> [String: JSONValue] {
            try #require(JSONDecoder().decode(JSONValue.self, from: requests[index].httpBody ?? Data()).objectValue)
        }
    }

    static func png(clear: Bool = false) -> Data {
        let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: (clear ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)!
        if !clear { context.fill(CGRect(x: 0, y: 0, width: 8, height: 8)) }
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    static func gemini(_ picture: Data = png()) -> String {
        #"{"steps":[{"type":"thought","content":[{"type":"image","data":"AAAA"}]},{"type":"model_output","content":[{"type":"text","text":"Here"},{"type":"image","mime_type":"image/png","data":"\#(picture.base64EncodedString())"}]}]}"#
    }

    private func crew(_ service: Service, calls: [ToolCall], key brand: String = "gemini", fullAccess: Bool = false) throws -> (AppModel, UUID, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let provider = ScriptedProvider(calls.map { [.toolCall($0)] } + [[.text("Done.")]])
        let model = AppModel.offline(
            store: StateStore(fileURL: directory.appendingPathComponent("state.json")), secrets: MemorySecrets(),
            makeProvider: { _, _ in provider }, imageFetch: { try await service.fetch($0) }
        )
        let paying = try #require(model.providers.first { $0.brand == brand && $0.requiresKey })
        var agent = try #require(model.agents.first)
        try model.setAPIKey("k-brain", for: agent.providerID)
        try model.setAPIKey("k-test", for: paying.id)
        agent.fullAccess = fullAccess
        model.updateAgent(agent)
        model.state.updateConversation(for: agent.id) { $0.loadedTools = ["make_image"] }
        return (model, agent.id, directory)
    }

    private func call(_ arguments: String) -> ToolCall { ToolCall(id: UUID().uuidString, name: "make_image", arguments: arguments) }

    private func waiting(_ model: AppModel, _ agent: UUID) async throws -> ChatMessage {
        for _ in 0..<500 {
            if let card = model.messages(for: agent).last(where: { $0.activity?.status == .waiting }) { return card }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw ImageProblem("no card")
    }

    @Test func offeredOnlyWithAKey() throws {
        let (model, _, directory) = try crew(Service(""), calls: [])
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(model.imageTools().map(\.name) == ["make_image"])
        let paying = try #require(model.imageMakers.first)
        #expect(paying.maker == .gemini)
        try model.setAPIKey("", for: paying.providerID)
        #expect(model.imageTools().isEmpty)
    }

    /// Full access lets commands through without a card; spending the person's money still asks.
    @Test func asksEvenWithFullAccessThenSavesAndShows() async throws {
        let service = Service(Self.gemini())
        let (model, agent, directory) = try crew(service, calls: [call(#"{"prompt":"A villa at dusk","name":"Summer héro!","aspect_ratio":"9:16"}"#)], fullAccess: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        model.send("make it", to: agent)
        let card = try await waiting(model, agent)
        #expect(card.activity?.kind == .picture)
        #expect(card.activity?.reason?.contains("billed to your Gemini key") == true)
        #expect(service.requests.isEmpty)
        model.resolveApproval(card.id, approve: true)
        await model.waitForReply(agent)

        let request = try #require(service.requests.first)
        #expect(request.url?.absoluteString == "https://generativelanguage.googleapis.com/v1beta/interactions")
        #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "k-test")
        let body = try service.body()
        #expect(body["model"]?.stringValue == "gemini-nano-banana-3")
        #expect(body["response_format"]?.objectValue?["aspect_ratio"]?.stringValue == "9:16")
        let done = try #require(model.messages(for: agent).first { $0.id == card.id }?.activity)
        #expect(done.status == .done)
        #expect(done.files == ["media/summer-hero.png"])
        #expect(done.folds == false)
        #expect(FileManager.default.contents(atPath: model.workspace(for: agent).root.appendingPathComponent("media/summer-hero.png").path) == Self.png())
        #expect(model.work(of: agent).first?.path == "media/summer-hero.png")
    }

    @Test func aNoSendsNothing() async throws {
        let service = Service(Self.gemini())
        let (model, agent, directory) = try crew(service, calls: [call(#"{"prompt":"A villa","name":"villa"}"#)])
        defer { try? FileManager.default.removeItem(at: directory) }
        model.send("make it", to: agent)
        model.resolveApproval(try await waiting(model, agent).id, approve: false)
        await model.waitForReply(agent)
        #expect(service.requests.isEmpty)
    }

    @Test func editsGoToOpenAIWithTheirReferences() async throws {
        let service = Service(#"{"data":[{"b64_json":"\#(Self.png().base64EncodedString())"}]}"#)
        let (model, agent, directory) = try crew(service, calls: [
            call(#"{"prompt":"Night","name":"night","references":["../../outside.png"]}"#),
            call(#"{"prompt":"Night","name":"night","aspect_ratio":"16:9","references":["logo.png"],"transparent":true}"#),
        ], key: "openai")
        defer { try? FileManager.default.removeItem(at: directory) }
        let space = model.workspace(for: agent)
        try space.prepare()
        try Self.png(clear: true).write(to: space.root.appendingPathComponent("logo.png"))
        model.send("edit it", to: agent)
        let card = try await waiting(model, agent)
        #expect(card.activity?.reason?.contains("Sends logo.png") == true)
        model.resolveApproval(card.id, approve: true)
        await model.waitForReply(agent)
        // The path outside the folder never got as far as a card or a request.
        #expect(service.requests.count == 1)
        #expect(service.requests[0].url?.absoluteString == "https://api.openai.com/v1/images/edits")
        #expect(service.requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer k-test")
        let body = try service.body()
        #expect(body["size"]?.stringValue == "1536x864")
        #expect(body["background"]?.stringValue == "transparent")
        // Still a PNG, so what was clear stays clear.
        #expect(body["images"]?.arrayValue?.first?.objectValue?["image_url"]?.stringValue?.hasPrefix("data:image/png;base64,") == true)
    }

    @Test func aRefusalIsSaidAndNothingIsSaved() async throws {
        let service = Service(#"{"error":{"code":"moderation_blocked","message":"blocked"}}"#)
        let (model, agent, directory) = try crew(service, calls: [call(#"{"prompt":"x","name":"x"}"#)], key: "openai")
        defer { try? FileManager.default.removeItem(at: directory) }
        model.send("make it", to: agent)
        let card = try await waiting(model, agent)
        model.resolveApproval(card.id, approve: true)
        await model.waitForReply(agent)
        let failed = try #require(model.messages(for: agent).first { $0.id == card.id }?.activity)
        #expect(failed.status == .failed)
        #expect(failed.output?.contains("refused") == true)
        #expect(failed.files == nil)
    }

    @Test func shapesFitGPTImage() {
        for shape in ImageMaker.Shape.allCases {
            let sides = shape.pixels.split(separator: "x").compactMap { Int($0) }
            #expect(sides.count == 2 && sides.allSatisfy { $0 % 16 == 0 })
            #expect((655_360...8_294_400).contains(sides[0] * sides[1]))
            let words = shape.rawValue.split(separator: ":").compactMap { Double($0) }
            #expect(abs(Double(sides[0]) / Double(sides[1]) - words[0] / words[1]) < 0.01)
        }
    }

    // MARK: What connected apps send

    @Test func aConnectorsPictureIsKept() {
        let result = MCPClient.parseToolResult(.object(["content": .array([
            .object(["type": .string("text"), "text": .string("Here it is")]),
            .object(["type": .string("image"), "mimeType": .string("image/png"), "data": .string(Self.png().base64EncodedString())]),
        ])]))
        #expect(result.text == "Here it is\n[image: image/png]")
        #expect(result.media == [ReceivedMedia(mediaType: "image/png", data: Self.png())])
    }

    @Test func mediaIsNamedByItsBytesAndNeverOverwrites() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let space = Workspace(root: root)
        try space.prepare()
        let picture = ReceivedMedia(mediaType: "image/webp", data: Self.png())
        #expect(try space.saveMedia(picture, named: "../../Hero") == "media/hero.png")
        #expect(try space.saveMedia(picture, named: "hero") == "media/hero-2.png")
        #expect(try space.saveMedia(picture, named: "🙂") == "media/picture.png")
        #expect(try space.saveMedia(ReceivedMedia(mediaType: "image/png", data: Data("#!/bin/sh\nrm".utf8)), named: "x") == nil)
        #expect(try space.saveMedia(ReceivedMedia(mediaType: "image/png", data: Data("<html></html>".utf8)), named: "x") == nil)
        let film = Data([0, 0, 0, 24]) + Data("ftypisom".utf8) + Data(count: 20)
        #expect(try space.saveMedia(ReceivedMedia(mediaType: "video/mp4", data: film), named: "reel") == "media/reel.mp4")
    }

    @Test func workspacePathsAreMedia() {
        #expect(RichBlock.parse("![Hero](media/hero.png)") == [.media(kind: .image, alt: "Hero", url: "media/hero.png")])
        #expect(RichBlock.parse("![](media/my%20reel.mp4)") == [.media(kind: .video, alt: "my reel.mp4", url: "media/my reel.mp4")])
        for raw in ["![x](notes.md)", "![x](//host/a.png)", "![x](javascript:a.png)", "![x](~/a.png)"] {
            #expect(!RichBlock.parse(raw).contains { if case .media = $0 { true } else { false } })
        }
    }
}
