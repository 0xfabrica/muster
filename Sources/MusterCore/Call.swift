import Foundation
#if os(macOS)
import AVFoundation
import Speech
#endif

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
    /// Returns what the person said once they pause or `finish()` is called, or nil when cancelled
    /// via `stop()`. Reports how loud they are as it goes.
    func listen(level: @escaping @Sendable (Double) -> Void) async throws -> String?
    /// Cancels the turn immediately and discards any partial words; `listen` resolves to nil.
    func stop()
    /// Stops recording and flushes any partial words recognized so far (used by push-to-talk release).
    func finish()
}

public extension CallListening {
    func finish() { stop() }
}

public enum CallError: Error, Equatable, LocalizedError {
    case notAllowed(String)
    case unavailable
    case onDeviceSpeechUnavailable

    public var errorDescription: String? {
        switch self {
        case let .notAllowed(what): "Muster may not use \(what). Allow it in System Settings ▸ Privacy & Security."
        case .unavailable: "Speech recognition is not available on this Mac right now."
        case .onDeviceSpeechUnavailable: "On-device speech recognition is unavailable for this language on this Mac. Download offline dictation in System Settings or enable remote audio explicitly."
        }
    }
}

/// Pure state machine coordinating speech authorization races, partial transcription buffering,
/// finalize-on-release vs cancel-on-stop, so `SpeechListener` behavior is unit-tested offline.
public struct SpeechTurnState: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case authorizing
        case listening
        case finalizing
        case finished
    }

    public var phase: Phase = .authorizing
    public var heard: String = ""
    public var stoppedBeforeStart: Bool = false
    public var finishedBeforeStart: Bool = false

    public init() {}

    /// Called when microphone + speech authorization completes. Returns false if stop/finish already happened.
    public mutating func didAuthorize() -> Bool {
        guard phase == .authorizing, !stoppedBeforeStart, !finishedBeforeStart else {
            phase = .finished
            return false
        }
        phase = .listening
        return true
    }

    public mutating func receiveTranscript(_ text: String, isFinal: Bool) -> String?? {
        guard phase == .listening || phase == .finalizing else { return nil }
        heard = text
        if isFinal {
            phase = .finished
            let trimmed = heard.trimmingCharacters(in: .whitespacesAndNewlines)
            return .some(trimmed.isEmpty ? nil : trimmed)
        }
        return nil
    }

    public mutating func receiveError() -> String?? {
        guard phase == .listening || phase == .finalizing else { return nil }
        phase = .finished
        let trimmed = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        return .some(trimmed.isEmpty ? nil : trimmed)
    }

    /// Push-to-talk release: stop audio capture and flush partial text (or resolve immediately if
    /// already finalized/not yet started). Returns `.some(text?)` to resolve immediately, or `nil`
    /// to wait briefly for `SFSpeechRecognizer`'s final flush before calling `finalizeTimeoutElapsed()`.
    public mutating func requestFinish() -> String?? {
        switch phase {
        case .authorizing:
            finishedBeforeStart = true
            phase = .finished
            return .some(nil)
        case .listening:
            phase = .finalizing
            return nil
        case .finalizing, .finished:
            return nil
        }
    }

    /// Bounded flush deadline expired after `requestFinish()`: emit best partial transcript seen so far.
    public mutating func finalizeTimeoutElapsed() -> String?? {
        guard phase == .finalizing else { return nil }
        phase = .finished
        let trimmed = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        return .some(trimmed.isEmpty ? nil : trimmed)
    }

    /// Cancel: discard all partial words immediately and resolve to nil.
    public mutating func requestCancel() -> String?? {
        switch phase {
        case .authorizing:
            stoppedBeforeStart = true
            phase = .finished
            return .some(nil)
        case .listening, .finalizing:
            heard = ""
            phase = .finished
            return .some(nil)
        case .finished:
            return nil
        }
    }
}

#if os(macOS)
/// The Mac's own speech recognition, on the device when it can be: the microphone through
/// `AVAudioEngine`, words through `SFSpeechRecognizer`, and a turn ends after a short pause or
/// when `finish()` flushes the partial transcript on push-to-talk release.
public final class SpeechListener: CallListening, @unchecked Sendable {
    /// A pause this long after some words ends the turn.
    static let pause: TimeInterval = 1.3
    /// Bounded wait for `SFSpeechRecognizer` to flush its final result after `finish()`.
    static let finalizeGrace: TimeInterval = 0.35

    private let lock = NSLock()
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var timer: DispatchSourceTimer?
    private var continuation: CheckedContinuation<String?, Error>?
    private var tapInstalled = false
    private var turnState = SpeechTurnState()
    private var changed = Date()
    private var finalizeDeadline: Date?
    private var lastLevel = Date.distantPast

    public init() {}

    public func listen(level: @escaping @Sendable (Double) -> Void) async throws -> String? {
        lock.withLock {
            turnState = SpeechTurnState()
            changed = Date()
            finalizeDeadline = nil
        }
        try await Self.authorize()
        try Task.checkCancellation()
        let canStart = lock.withLock { turnState.didAuthorize() }
        guard canStart else { return nil }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let shouldResumeNil = lock.withLock { () -> Bool in
                    if turnState.phase == .finished { return true }
                    self.continuation = continuation
                    changed = Date()
                    return false
                }
                if shouldResumeNil {
                    continuation.resume(returning: nil)
                    return
                }
                do {
                    try start(level: level)
                } catch {
                    complete(throwing: error)
                }
            }
        } onCancel: {
            self.stop()
        }
    }

    /// Cancels recognition and discards any partial dictation.
    public func stop() {
        _ = lock.withLock { turnState.requestCancel() }
        complete(with: nil, cancelTask: true)
    }

    /// Stops recording and flushes the best recognized transcript within `finalizeGrace`.
    public func finish() {
        let immediate = lock.withLock { () -> String?? in
            let result = turnState.requestFinish()
            if result == nil {
                finalizeDeadline = Date().addingTimeInterval(Self.finalizeGrace)
            }
            return result
        }
        if let resolved = immediate {
            complete(with: resolved, cancelTask: true)
            return
        }
        // Stop audio capture immediately and end audio on the recognition request so SFSpeechRecognizer
        // flushes its final transcription without cutting off partial words.
        let (req, hadTap) = lock.withLock { () -> (SFSpeechAudioBufferRecognitionRequest?, Bool) in
            let had = tapInstalled
            tapInstalled = false
            return (request, had)
        }
        if engine.isRunning { engine.stop() }
        if hadTap { engine.inputNode.removeTap(onBus: 0) }
        req?.endAudio()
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
                let resolved = lock.withLock { () -> String?? in
                    changed = Date()
                    return turnState.receiveTranscript(result.bestTranscription.formattedString, isFinal: result.isFinal)
                }
                if let resolved { complete(with: resolved, cancelTask: false) }
            } else if error != nil {
                let resolved = lock.withLock { turnState.receiveError() }
                if let resolved { complete(with: resolved, cancelTask: true) }
            }
        }
        lock.withLock { self.task = task }

        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + 0.05, repeating: 0.05)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let now = Date()
            let resolved = lock.withLock { () -> String?? in
                if turnState.phase == .finalizing, let deadline = finalizeDeadline, now >= deadline {
                    return turnState.finalizeTimeoutElapsed()
                }
                let text = turnState.heard
                let quiet = now.timeIntervalSince(changed)
                if turnState.phase == .listening, !text.isEmpty, quiet > Self.pause {
                    turnState.phase = .finished
                    return .some(text)
                }
                return nil
            }
            if let resolved { complete(with: resolved, cancelTask: true) }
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

    private func complete(with text: String?, cancelTask: Bool) {
        guard let continuation = tearDown(cancelTask: cancelTask) else { return }
        continuation.resume(returning: text)
    }

    private func complete(throwing error: Error) {
        guard let continuation = tearDown(cancelTask: true) else { return }
        continuation.resume(throwing: error)
    }

    /// Stops the microphone and recognition; hands back who waits, once.
    private func tearDown(cancelTask: Bool) -> CheckedContinuation<String?, Error>? {
        let (waiting, request, task, timer, hadTap) = lock.withLock {
            defer {
                continuation = nil
                self.request = nil
                self.task = nil
                self.timer = nil
                tapInstalled = false
                finalizeDeadline = nil
            }
            return (continuation, self.request, self.task, self.timer, tapInstalled)
        }
        timer?.cancel()
        if engine.isRunning { engine.stop() }
        if hadTap { engine.inputNode.removeTap(onBus: 0) }
        request?.endAudio()
        if cancelTask { task?.cancel() } else { task?.finish() }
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
#endif
