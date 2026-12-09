import AVFoundation
import Foundation
import Speech

/// Talking with a teammate out loud (ADR 0042): Muster listens until the person pauses, sends what
/// it heard as a message, says the answer, and listens again. Turns, not a stream: the words land
/// in the chat as they always do, so a call leaves a written record.
public struct Call: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case listening
        case thinking
        case speaking
    }

    public let agentID: UUID
    public var phase: Phase = .listening
    public var muted = false

    public init(agentID: UUID) {
        self.agentID = agentID
    }

    /// The line under the face: what the call is doing now.
    public var status: String {
        if muted { return "Muted" }
        return switch phase {
        case .listening: "Listening"
        case .thinking: "Thinking"
        case .speaking: "Speaking"
        }
    }

    /// What the teammate reads with a spoken message, so its answer is made to be heard.
    static let note = "[Said aloud in a call. Answer in two or three short spoken sentences: no lists, tables, links or code.]"
}

/// Hears one turn of the person's speech.
public protocol CallListening: AnyObject, Sendable {
    /// Returns what the person said once they pause, or nil when stopped first. Reports how loud
    /// they are as it goes.
    func listen(level: @escaping @Sendable (Double) -> Void) async throws -> String?
    /// Ends the turn now; `listen` returns what it had, or nil.
    func stop()
}

public enum CallError: Error, Equatable, LocalizedError {
    case notAllowed(String)
    case unavailable

    public var errorDescription: String? {
        switch self {
        case let .notAllowed(what): "Muster may not use \(what). Allow it in System Settings ▸ Privacy & Security."
        case .unavailable: "Speech recognition is not available on this Mac right now."
        }
    }
}

/// The Mac's own speech recognition, on the device when it can be: the microphone through
/// `AVAudioEngine`, words through `SFSpeechRecognizer`, and a turn ends after a short pause.
public final class SpeechListener: CallListening, @unchecked Sendable {
    /// A pause this long after some words ends the turn.
    static let pause: TimeInterval = 1.3

    private let lock = NSLock()
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var timer: DispatchSourceTimer?
    private var continuation: CheckedContinuation<String?, Error>?
    private var tapInstalled = false
    private var heard = ""
    private var changed = Date()
    private var lastLevel = Date.distantPast

    public init() {}

    public func listen(level: @escaping @Sendable (Double) -> Void) async throws -> String? {
        try await Self.authorize()
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    self.continuation = continuation
                    heard = ""
                    changed = Date()
                }
                do {
                    try start(level: level)
                } catch {
                    finish(throwing: error)
                }
            }
        } onCancel: {
            self.stop()
        }
    }

    public func stop() {
        finish(with: nil)
    }

    private func start(level: @escaping @Sendable (Double) -> Void) throws {
        guard let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(),
              recognizer.isAvailable else { throw CallError.unavailable }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }
        lock.withLock { self.request = request }

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CallError.unavailable }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            request.append(buffer)
            self?.report(Self.loudness(of: buffer), to: level)
        }
        lock.withLock { tapInstalled = true }
        engine.prepare()
        try engine.start()

        let task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            if let result {
                lock.withLock {
                    heard = result.bestTranscription.formattedString
                    changed = Date()
                }
                if result.isFinal { finish(with: lock.withLock { heard }) }
            } else if error != nil {
                let text = lock.withLock { heard }
                finish(with: text.isEmpty ? nil : text)
            }
        }
        lock.withLock { self.task = task }

        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + 0.2, repeating: 0.2)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let (text, quiet) = lock.withLock { (heard, Date().timeIntervalSince(changed)) }
            if !text.isEmpty, quiet > Self.pause { finish(with: text) }
        }
        lock.withLock { self.timer = timer }
        timer.resume()
    }

    /// About a dozen level readings a second: enough for the bars, not a redraw per buffer.
    private func report(_ loudness: Double, to level: @Sendable (Double) -> Void) {
        let due = lock.withLock { () -> Bool in
            guard Date().timeIntervalSince(lastLevel) > 0.08 else { return false }
            lastLevel = Date()
            return true
        }
        if due { level(loudness) }
    }

    private func finish(with text: String?) {
        guard let continuation = tearDown() else { return }
        continuation.resume(returning: text)
    }

    private func finish(throwing error: Error) {
        guard let continuation = tearDown() else { return }
        continuation.resume(throwing: error)
    }

    /// Stops the microphone and recognition; hands back who waits, once.
    private func tearDown() -> CheckedContinuation<String?, Error>? {
        let (waiting, request, task, timer, hadTap) = lock.withLock {
            defer {
                continuation = nil
                self.request = nil
                self.task = nil
                self.timer = nil
                tapInstalled = false
            }
            return (continuation, self.request, self.task, self.timer, tapInstalled)
        }
        timer?.cancel()
        if engine.isRunning { engine.stop() }
        if hadTap { engine.inputNode.removeTap(onBus: 0) }
        request?.endAudio()
        task?.cancel()
        return waiting
    }

    /// Loudness of a buffer, 0 to 1, from its RMS on a 50 dB range.
    static func loudness(of buffer: AVAudioPCMBuffer) -> Double {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for index in 0..<Int(buffer.frameLength) { sum += samples[index] * samples[index] }
        let rms = (sum / Float(buffer.frameLength)).squareRoot()
        let decibels = 20 * log10(max(rms, 0.000_01))
        return Double(min(max((decibels + 50) / 50, 0), 1))
    }

    private static func authorize() async throws {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw CallError.notAllowed("the microphone") }
        default: throw CallError.notAllowed("the microphone")
        }
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: break
        case .notDetermined:
            let status = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
            guard status == .authorized else { throw CallError.notAllowed("speech recognition") }
        default: throw CallError.notAllowed("speech recognition")
        }
    }
}
