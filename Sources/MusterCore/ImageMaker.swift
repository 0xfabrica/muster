import Foundation
#if os(macOS)
import ImageIO
import UniformTypeIdentifiers
#endif

/// The picture model a key the person already saved can use (ADR 0073).
public enum ImageMaker: String, CaseIterable, Sendable {
    case gemini, openAI = "openai"

    /// Gemini Nano Banana 3 and GPT Image 2.6, checked in each provider's docs on 2026-12-22.
    var model: String {
        switch self {
        case .gemini: "gemini-nano-banana-3"
        case .openAI: "gpt-image-2.6-sunburst"
        }
    }

    public var title: String {
        switch self {
        case .gemini: "Nano Banana 3"
        case .openAI: "GPT Image 2.6"
        }
    }

    /// Whose key pays, in the words Settings uses.
    public var keyName: String { self == .gemini ? "Gemini" : "OpenAI" }

    /// The maker a provider's key opens, if any.
    static func maker(for provider: ProviderConfig) -> ImageMaker? {
        guard LocalBrain(providerID: provider.id) == nil, provider.id != ChatGPTPlan.providerID else { return nil }
        switch provider.baseURL.host()?.lowercased() {
        case "generativelanguage.googleapis.com": return .gemini
        case "api.openai.com": return .openAI
        default: return nil
        }
    }

    static let maxReferences = 6

    public enum Shape: String, CaseIterable, Sendable {
        case square = "1:1", portrait = "4:5", tall = "3:4", story = "9:16"
        case landscape = "5:4", wide = "4:3", film = "16:9", banner = "21:9"

        /// GPT Image takes pixels: multiples of 16, inside its limits.
        var pixels: String {
            switch self {
            case .square: "1024x1024"
            case .portrait: "1024x1280"
            case .tall: "1152x1536"
            case .story: "864x1536"
            case .landscape: "1280x1024"
            case .wide: "1536x1152"
            case .film: "1536x864"
            case .banner: "1792x768"
            }
        }
    }

    public struct Order: Sendable {
        public var prompt: String
        public var shape: Shape = .square
        public var transparent = false
        public var references: [TurnImage] = []
    }

    func request(for order: Order, key: String) throws -> URLRequest {
        let address = switch self {
        case .gemini: "https://generativelanguage.googleapis.com/v1beta/interactions"
        case .openAI: "https://api.openai.com/v1/images/" + (order.references.isEmpty ? "generations" : "edits")
        }
        var request = URLRequest(url: URL(string: address)!, timeoutInterval: 240)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: JSONValue] = ["model": .string(model)]
        switch self {
        case .gemini:
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            request.setValue("2026-05-20", forHTTPHeaderField: "Api-Revision")
            var input: [JSONValue] = [.object(["type": .string("text"), "text": .string(order.prompt)])]
            input += order.references.map {
                .object(["type": .string("image"), "mime_type": .string($0.mediaType), "data": .string($0.data.base64EncodedString())])
            }
            body["input"] = .array(input)
            var format: [String: JSONValue] = [
                "type": .string("image"), "mime_type": .string("image/png"),
                "aspect_ratio": .string(order.shape.rawValue), "image_size": .string("2K"),
            ]
            if order.transparent { format["background"] = .string("transparent") }
            body["response_format"] = .object(format)
        case .openAI:
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            body["prompt"] = .string(order.prompt)
            body["size"] = .string(order.shape.pixels)
            body["output_format"] = .string("png")
            if order.transparent { body["background"] = .string("transparent") }
            if !order.references.isEmpty {
                body["images"] = .array(order.references.map { .object(["image_url": .string($0.dataURL)]) })
            }
        }
        request.httpBody = try JSONEncoder().encode(JSONValue.object(body))
        return request
    }

    /// The finished picture, or why there is none, in words the teammate can pass on.
    func picture(from data: Data) throws -> Data {
        guard let body = (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue else {
            throw ImageProblem("\(keyName) sent something that is not a picture.")
        }
        if let error = body["error"]?.objectValue {
            if error["code"]?.stringValue == "moderation_blocked" {
                throw ImageProblem("\(keyName) refused this description or its reference pictures. Change them before trying again.")
            }
            throw ImageProblem("\(keyName): \(String((error["message"]?.stringValue ?? "it could not make the picture").prefix(400)))")
        }
        let encoded: String? = switch self {
        case .gemini:
            // The model may think in pictures first; the answer is the last one it gives.
            body["steps"]?.arrayValue?.compactMap(\.objectValue)
                .filter { $0["type"]?.stringValue == "model_output" }
                .flatMap { $0["content"]?.arrayValue ?? [] }.compactMap(\.objectValue)
                .last { $0["type"]?.stringValue == "image" }?["data"]?.stringValue
        case .openAI:
            body["data"]?.arrayValue?.first?.objectValue?["b64_json"]?.stringValue
        }
        guard let encoded, let picture = Data(base64Encoded: encoded), !picture.isEmpty else {
            throw ImageProblem("\(keyName) answered without a picture. It may have refused the description; reword it before trying again.")
        }
        return picture
    }

    /// A refusal is explained in the body, whatever the status says.
    public static func fetch(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        if let status = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status),
           (try? JSONDecoder().decode(JSONValue.self, from: data))?.objectValue?["error"] == nil {
            throw ImageProblem("The picture service answered HTTP \(status).")
        }
        return data
    }
}

struct ImageProblem: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// A file that arrived as bytes: a picture made here, or one a connected app sent back.
public struct ReceivedMedia: Equatable, Sendable {
    public var mediaType: String
    public var data: Data

    public init(mediaType: String, data: Data) {
        self.mediaType = mediaType
        self.data = data
    }

    /// Beyond this a result is a download, not something to keep beside a chat.
    static let largest = 60_000_000

    /// The extension the bytes deserve, not the one the sender claims: a page or a program that
    /// calls itself a picture is not saved.
    var fileExtension: String? {
        guard !data.isEmpty, data.count <= Self.largest else { return nil }
        let head = [UInt8](data.prefix(12))
        #if os(macOS)
        if let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
           let type = CGImageSourceGetType(source) {
            return UTType(type as String)?.preferredFilenameExtension.map { $0 == "jpeg" ? "jpg" : $0 }
        }
        #else
        if head.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "png" }
        if head.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if head.starts(with: "GIF8".utf8) { return "gif" }
        #endif
        if head.count == 12, head[4...7].elementsEqual("ftyp".utf8) {
            return mediaType.hasPrefix("audio/") ? "m4a" : head[8...9].elementsEqual("qt".utf8) ? "mov" : "mp4"
        }
        if head.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) { return "webm" }
        if head.starts(with: "ID3".utf8) || (head.count > 1 && head[0] == 0xFF && head[1] & 0xE0 == 0xE0) { return "mp3" }
        if head.starts(with: "RIFF".utf8), head.count == 12, head[8...11].elementsEqual("WAVE".utf8) { return "wav" }
        return nil
    }
}

extension Workspace {
    public static let mediaFolder = "media"

    /// Saves a picture, video or sound under `media/`, never over a file that is there. Nil when
    /// the bytes are none of those.
    func saveMedia(_ media: ReceivedMedia, named name: String) throws -> String? {
        guard let ext = media.fileExtension else { return nil }
        let words = name.lowercased().folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        var stem = ""
        for word in words where stem.count + word.count < 48 { stem += (stem.isEmpty ? "" : "-") + word }
        if stem.isEmpty { stem = "picture" }
        try FileManager.default.createDirectory(at: resolve(Self.mediaFolder), withIntermediateDirectories: true)
        for number in 1...999 {
            let path = "\(Self.mediaFolder)/\(stem)\(number == 1 ? "" : "-\(number)").\(ext)"
            do {
                try media.data.write(to: resolve(path), options: .withoutOverwriting)
                return path
            } catch CocoaError.fileWriteFileExists { continue }
        }
        return nil
    }
}
