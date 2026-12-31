import Foundation

/// Making pictures with a key the person already saved, and keeping the ones connected apps send
/// back (ADR 0073).
extension AppModel {
    /// The makers whose key is saved, Nano Banana first.
    var imageMakers: [(maker: ImageMaker, providerID: UUID)] {
        ImageMaker.allCases.compactMap { maker in
            rest.providers.first { ImageMaker.maker(for: $0) == maker && !apiKey(for: $0.id).isEmpty }.map { (maker, $0.id) }
        }
    }

    /// Offered only while a key can pay for it.
    func imageTools() -> [ToolSpec] {
        let makers = imageMakers
        guard !makers.isEmpty else { return [] }
        func text(_ description: String) -> JSONValue { .object(["type": .string("string"), "description": .string(description)]) }
        func choice(_ values: [String], _ description: String) -> JSONValue {
            .object(["type": .string("string"), "enum": .array(values.map(JSONValue.string)), "description": .string(description)])
        }
        return [ToolSpec(
            name: "make_image",
            description: """
            Make one picture, or edit pictures from your workspace, with \(makers.map(\.maker.title).joined(separator: " or ")). \
            Each call costs the person money and asks them first. It is saved in media/ and shown in the chat.
            """,
            parameters: .object([
                "type": .string("object"),
                "properties": .object([
                    "prompt": text("The whole picture in words: subject, setting, light, lens or style, and any exact text in quotes. For an edit, what changes and what stays."),
                    "name": text("A short file name, like \"summer hero\"."),
                    "aspect_ratio": choice(ImageMaker.Shape.allCases.map(\.rawValue), "9:16 for reels and stories, 4:5 for feeds, 16:9 for video frames. 1:1 if left out."),
                    "references": .object([
                        "type": .string("array"), "items": .object(["type": .string("string")]),
                        "description": .string("Workspace paths of pictures to edit or keep consistent with (a product, a character, a style), up to \(ImageMaker.maxReferences)."),
                    ]),
                    "transparent": .object(["type": .string("boolean"), "description": .string("A clear background, for logos and cut-outs.")]),
                    "maker": choice(makers.map(\.maker.rawValue), "Leave out for the first one available."),
                ]),
                "required": .array([.string("prompt"), .string("name")]),
            ])
        )]
    }

    func useImageMaker(_ call: ToolCall, as agent: Agent) async -> String {
        struct Arguments: Decodable {
            let prompt: String?, name: String?, aspect_ratio: String?, references: [String]?, transparent: Bool?, maker: String?
        }
        guard let arguments = try? JSONDecoder().decode(Arguments.self, from: Data(call.arguments.utf8)),
              let prompt = arguments.prompt?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty
        else { return "Error: make_image needs a prompt." }
        let makers = imageMakers
        guard let chosen = makers.first(where: { $0.maker.rawValue == arguments.maker }) ?? makers.first else {
            return "Error: no Gemini or OpenAI key is saved. Ask \(userName) to add one in Settings, under Brains."
        }
        guard let shape = ImageMaker.Shape(rawValue: arguments.aspect_ratio ?? "1:1") else {
            return "Error: aspect_ratio must be one of \(ImageMaker.Shape.allCases.map(\.rawValue).joined(separator: ", "))."
        }
        let paths = arguments.references ?? []
        guard paths.count <= ImageMaker.maxReferences else { return "Error: at most \(ImageMaker.maxReferences) reference pictures." }
        guard let space = localWorkspace(for: agent.id) else { return "Error: \(DestinationError.localFiles.localizedDescription)" }
        var order = ImageMaker.Order(prompt: prompt, shape: shape, transparent: arguments.transparent ?? false)
        for path in paths {
            guard let url = try? space.resolve(path), let picture = await Self.reference(at: url) else {
                return "Error: \(path) is not a picture in your workspace."
            }
            order.references.append(picture)
        }

        // Always asks, full access or not: it spends the person's money (ADR 0073).
        var terms = "\(chosen.maker.title) · \(shape.rawValue) · billed to your \(chosen.maker.keyName) key"
        if !paths.isEmpty { terms += "\nSends \(paths.joined(separator: ", "))" }
        guard let card = await showCard(
            Activity(kind: .picture, subject: prompt, reason: terms, app: chosen.maker.title), to: agent.id, asking: true
        ) else { return saidNo }

        do {
            let data = try await imageFetch(chosen.maker.request(for: order, key: apiKey(for: chosen.providerID)))
            let media = ReceivedMedia(mediaType: "image/png", data: try chosen.maker.picture(from: data))
            guard let path = try space.saveMedia(media, named: arguments.name ?? prompt) else {
                throw ImageProblem("\(chosen.maker.keyName) sent something that is not a picture.")
            }
            updateMessage(card.id, in: agent.id) {
                $0.activity?.status = .done
                $0.activity?.files = [path]
            }
            save()
            return "Saved as \(path). \(userName) already sees it in the chat, so do not show or link it again. To change it, call make_image with it in references."
        } catch {
            let stopped = Task.isCancelled
            let problem = stopped ? "Stopped. If it had started, it may still be billed." : error.localizedDescription
            settle(card.id, of: agent.id, .failed, output: problem)
            return stopped ? "Stopped." : "Error: \(problem) Do not repeat the call unchanged: each one is paid."
        }
    }

    private static func reference(at url: URL) async -> TurnImage? {
        await Task.detached(priority: .userInitiated) { PictureData.prepare(url, keepsTransparency: true) }.value
    }

    /// Keeps the pictures, videos and sounds a connected app sent back as bytes, and says where.
    func keepMedia(_ media: [ReceivedMedia], from tool: String, card: UUID, for agentID: UUID) -> String {
        guard !media.isEmpty else { return "" }
        let space = localWorkspace(for: agentID)
        try? space?.prepare()
        let paths = media.compactMap { try? space?.saveMedia($0, named: tool) }
        guard !paths.isEmpty else { return "\n[It sent \(media.count == 1 ? "a file" : "\(media.count) files") Muster could not save.]" }
        updateMessage(card, in: agentID) { $0.activity?.files = paths }
        return "\n[Saved in your workspace as \(paths.joined(separator: ", ")). \(userName) already sees \(paths.count == 1 ? "it" : "them") in the chat.]"
    }
}
