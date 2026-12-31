import Foundation
#if os(macOS)
@preconcurrency import AVFoundation
#endif

/// A short reply the person can hear. The words stay in the chat either way.
public struct VoiceNote: Codable, Equatable, Sendable {
    public static let limit = 600

    public var text: String

    public init(text: String) {
        self.text = text
    }

    /// Plain words, cut at a sentence when they are longer than a note should be.
    public static func clip(_ text: String) -> String {
        let flat = text
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard flat.count > limit else { return flat }
        let head = flat.prefix(limit)
        if let end = head.lastIndex(of: ".") {
            return String(head[...end])
        }
        return String(head).trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// How notes are spoken. Nil voice is the Mac's default.
public struct SpeechChoice: Codable, Equatable, Sendable {
    /// A voice installed on the Mac. Nil is the system default.
    public var macVoice: String?
    /// Speak with OpenAI's voice. The words leave the Mac only when this is on and a key is saved.
    public var useProvider: Bool
    public var providerVoice: String

    /// An ElevenLabs voice from the person's own account. When set and its key is saved, it
    /// speaks instead of OpenAI or the Mac.
    public var elevenLabsVoice: ElevenLabs.Voice?

    public static let providerVoices = ["alloy", "echo", "fable", "onyx", "nova", "shimmer"]

    public init(macVoice: String? = nil, useProvider: Bool = false, providerVoice: String = "alloy", elevenLabsVoice: ElevenLabs.Voice? = nil) {
        self.macVoice = macVoice
        self.useProvider = useProvider
        self.providerVoice = Self.providerVoices.contains(providerVoice) ? providerVoice : "alloy"
        self.elevenLabsVoice = elevenLabsVoice
    }
}

/// Says a note out loud. Tests record the words instead of speaking.
public protocol VoiceSpeaker: Sendable {
    func speak(_ text: String, voice: String?) async
    func stop()
    func voices() -> [String]
}

/// Plays bytes a provider returned. Tests keep the bytes.
public protocol AudioPlaying: Sendable {
    func play(_ data: Data) async throws
    func stop()
}

public enum SpeechError: Error, Equatable {
    case provider
}

/// The request OpenAI's documented speech endpoint expects.
/// ElevenLabs' public API, with the person's own key: their voices, and a note said in one.
public enum ElevenLabs {
    public static let secretKey = "elevenlabs.apiKey"
    static let base = URL(string: "https://api.elevenlabs.io/v1")!

    public struct Voice: Codable, Hashable, Sendable, Identifiable {
        public var id: String
        public var name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }

    public static func voicesRequest(key: String) -> URLRequest {
        var request = URLRequest(url: base.appendingPathComponent("voices"))
        request.setValue(key, forHTTPHeaderField: "xi-api-key")
        return request
    }

    public static func voices(from data: Data) throws -> [Voice] {
        struct List: Decodable {
            struct Item: Decodable { let voice_id: String; let name: String }
            let voices: [Item]
        }
        return try JSONDecoder().decode(List.self, from: data).voices
            .map { Voice(id: $0.voice_id, name: $0.name) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The multilingual model, so a teammate that writes in Spanish is heard in Spanish.
    public static func speech(key: String, voice: Voice, text: String) -> URLRequest {
        var request = URLRequest(url: base.appendingPathComponent("text-to-speech").appendingPathComponent(voice.id))
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "xi-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("audio/mpeg", forHTTPHeaderField: "Accept")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["text": text, "model_id": "eleven_multilingual_v2"])
        return request
    }
}

public enum SpeechRequest {
    public static func openAI(baseURL: URL, key: String, text: String, voice: String) -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent("audio/speech"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let body = ["model": "tts-1", "input": text, "voice": voice]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    public static func fetch(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw SpeechError.provider
        }
        return data
    }
}

#if os(macOS)
/// The Mac's own voice.
public final class MacVoice: NSObject, VoiceSpeaker, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    private let synthesizer = AVSpeechSynthesizer()
    private let gate = NSLock()
    private var pending: CheckedContinuation<Void, Never>?

    override public init() {
        super.init()
        synthesizer.delegate = self
    }

    public func speak(_ text: String, voice: String?) async {
        let utterance = AVSpeechUtterance(string: text)
        if let voice, let match = AVSpeechSynthesisVoice.speechVoices().first(where: { $0.name == voice }) {
            utterance.voice = match
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let stale = gate.withLock { () -> CheckedContinuation<Void, Never>? in
                    let previous = pending
                    pending = continuation
                    return previous
                }
                stale?.resume()
                synthesizer.speak(utterance)
            }
        } onCancel: {
            self.stop()
        }
    }

    public func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        resume()
    }

    public func voices() -> [String] {
        let code = Locale.current.language.languageCode?.identifier ?? "en"
        let matching = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(code) }
        var seen: Set<String> = []
        return matching.map(\.name).filter { seen.insert($0).inserted }
    }

    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        resume()
    }

    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        resume()
    }

    private func resume() {
        let continuation = gate.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { pending = nil }
            return pending
        }
        continuation?.resume()
    }
}

/// Plays an mp3 a provider sent back.
public final class MacAudioPlayer: NSObject, AudioPlaying, AVAudioPlayerDelegate, @unchecked Sendable {
    private let gate = NSLock()
    nonisolated(unsafe) private var player: AVAudioPlayer?
    nonisolated(unsafe) private var pending: CheckedContinuation<Void, Never>?

    override public init() { super.init() }

    public func play(_ data: Data) async throws {
        let player = try AVAudioPlayer(data: data)
        player.delegate = self
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let (stalePlayer, stalePending) = gate.withLock { () -> (AVAudioPlayer?, CheckedContinuation<Void, Never>?) in
                    let oldPlayer = self.player
                    let oldPending = pending
                    self.player = player
                    pending = continuation
                    return (oldPlayer, oldPending)
                }
                stalePlayer?.stop()
                stalePending?.resume()
                if !player.play() { resume() }
            }
        } onCancel: {
            self.stop()
        }
    }

    nonisolated public func stop() {
        let (current, waiting) = gate.withLock { () -> (AVAudioPlayer?, CheckedContinuation<Void, Never>?) in
            defer {
                player = nil
                pending = nil
            }
            return (player, pending)
        }
        current?.stop()
        waiting?.resume()
    }

    public func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        resume()
    }

    public func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        resume()
    }

    private func resume() {
        let continuation = gate.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { pending = nil }
            return pending
        }
        continuation?.resume()
    }
}
#endif
