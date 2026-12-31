import Foundation
#if os(macOS)
import AVFoundation
import Speech
#endif

/// Continuous speech capture, single microphone ownership, per-segment deduplication, fast
/// endpointing, seamless recognizer renewal and self-speech echo gating for Muster Live (ADR 0060).

// MARK: Single microphone owner arbitration

/// Enforces that at most one feature (`Call`, `PushToTalk`, or `Live`) owns the microphone at a time.
public enum MicrophoneOwner: Equatable, Hashable, Sendable {
    case none
    case call(agentID: UUID)
    case pushToTalk(agentID: UUID)
    case live(sessionID: UUID, agentID: UUID)
}

// MARK: Continuous audio events & listener contract

/// Events emitted by a `LiveListening` implementation during a persistent Live session.
public enum LiveAudioEvent: Equatable, Sendable {
    /// Unstable partial transcript for visual preview and instant local stop/close checks.
    case partial(segmentID: UInt64, text: String, monotonicNanos: UInt64)
    /// Finalized utterance ready for local execution or teammate dispatch.
    case final(segmentID: UInt64, text: String, speechEndNanos: UInt64, transcribedNanos: UInt64)
    /// Normalized input loudness in 0...1 for visual level bars.
    case level(Double)
    /// Ephemeral mono 16-bit PCM audio chunk emitted ONLY when streaming to an opted-in Realtime provider.
    case pcm16Audio(Data, sampleRate: Int)
    /// Local on-device sound trigger detection (e.g. finger snap via SoundAnalysis, ADR 0061).
    case triggerDetected(LiveTriggerDetection)
    /// Audio device/route changed or macOS interrupted the audio engine.
    case interrupted(reason: String)
    /// Microphone or Speech Recognition permission was denied or revoked.
    case permissionDenied(String)
    /// Recoverable or fatal recognizer/network error.
    case error(String)
}

/// Thread-safe monotonic gate stamped synchronously at the exact origin of every listener
/// callback — BEFORE hopping to `MainActor` — so events emitted prior to mute, handover,
/// stopTask, error, or close are rejected deterministically even if Live resumes before the
/// `MainActor` hop executes.
final class LiveEventGate: @unchecked Sendable {
    struct Stamp: Equatable, Sendable {
        let sessionID: UUID
        let sessionGeneration: UInt64
        let audioEpoch: UInt64
        let commandEpoch: UInt64
    }

    private let lock = NSLock()
    private var sessionID: UUID?
    private var sessionGeneration: UInt64 = 0
    private var audioEpoch: UInt64 = 0
    private var commandEpoch: UInt64 = 0
    private var acceptingAudio: Bool = false
    private var acceptingCommands: Bool = false

    func reset(sessionID: UUID, sessionGeneration: UInt64) {
        lock.withLock {
            self.sessionID = sessionID
            self.sessionGeneration = sessionGeneration
            self.audioEpoch &+= 1
            self.commandEpoch &+= 1
            self.acceptingAudio = false
            self.acceptingCommands = false
        }
    }

    func setAccepting(audio: Bool, commands: Bool) {
        lock.withLock {
            self.acceptingAudio = audio
            self.acceptingCommands = commands
        }
    }

    /// Invalidates all prior audio and voice-command events immediately from the origin.
    func invalidateAll(accepting: Bool) {
        lock.withLock {
            self.audioEpoch &+= 1
            self.commandEpoch &+= 1
            self.acceptingAudio = accepting
            self.acceptingCommands = accepting
        }
    }

    /// Invalidates only pending audio chunks immediately (e.g. Realtime disconnect).
    func bumpAudioEpoch() {
        lock.withLock {
            self.audioEpoch &+= 1
        }
    }

    /// Invalidates all prior voice commands (e.g. `stopLiveTask`) without stopping new listening.
    func bumpCommandEpoch() {
        lock.withLock {
            self.commandEpoch &+= 1
        }
    }

    func close() {
        lock.withLock {
            self.sessionID = nil
            self.sessionGeneration &+= 1
            self.audioEpoch &+= 1
            self.commandEpoch &+= 1
            self.acceptingAudio = false
            self.acceptingCommands = false
        }
    }

    /// Stamps `event` synchronously at callback origin BEFORE jumping to `MainActor`.
    /// Returns `nil` immediately if the session/generation no longer matches or if the gate
    /// is currently closed for that event category.
    func stampAtOrigin(sessionID: UUID, sessionGeneration: UInt64, for event: LiveAudioEvent) -> Stamp? {
        lock.withLock {
            guard self.sessionID == sessionID,
                  self.sessionGeneration == sessionGeneration else { return nil }
            switch event {
            case .pcm16Audio:
                guard self.acceptingAudio else { return nil }
            case .partial, .final, .level, .triggerDetected:
                guard self.acceptingCommands else { return nil }
            case .interrupted, .permissionDenied, .error:
                break
            }
            return Stamp(
                sessionID: sessionID,
                sessionGeneration: sessionGeneration,
                audioEpoch: self.audioEpoch,
                commandEpoch: self.commandEpoch
            )
        }
    }

    func isValidSession(_ stamp: Stamp) -> Bool {
        lock.withLock {
            self.sessionID == stamp.sessionID && self.sessionGeneration == stamp.sessionGeneration
        }
    }

    func isValidAudio(_ stamp: Stamp) -> Bool {
        lock.withLock {
            self.sessionID == stamp.sessionID
                && self.sessionGeneration == stamp.sessionGeneration
                && self.audioEpoch == stamp.audioEpoch
                && self.acceptingAudio
        }
    }

    func isValidCommand(_ stamp: Stamp) -> Bool {
        lock.withLock {
            self.sessionID == stamp.sessionID
                && self.sessionGeneration == stamp.sessionGeneration
                && self.audioEpoch == stamp.audioEpoch
                && self.commandEpoch == stamp.commandEpoch
                && self.acceptingCommands
        }
    }
}

/// Persistent continuous microphone & speech recognition abstraction so Muster Live can be tested
/// deterministically offline with synthetic audio streams without touching the real microphone.
public protocol LiveListening: AnyObject, Sendable {
    func start(
        locale: Locale,
        endpointingPause: TimeInterval,
        onEvent: @escaping @Sendable (LiveAudioEvent) -> Void
    ) async throws
    func start(
        locale: Locale,
        endpointingPause: TimeInterval,
        streamPCM16: Bool,
        onEvent: @escaping @Sendable (LiveAudioEvent) -> Void
    ) async throws
    func start(
        locale: Locale,
        endpointingPause: TimeInterval,
        streamPCM16: Bool,
        soundTriggerDetector: (any LiveSoundTriggerDetecting)?,
        onEvent: @escaping @Sendable (LiveAudioEvent) -> Void
    ) async throws
    func setMuted(_ muted: Bool)
    /// Suppresses input while Muster's own spoken output is playing so self-speech never becomes commands.
    func setOutputDucking(_ active: Bool)
    /// Immediately stops capture, removes audio taps, cancels recognition and releases the microphone.
    func stop()
}

public extension LiveListening {
    func start(
        locale: Locale,
        endpointingPause: TimeInterval,
        streamPCM16: Bool,
        onEvent: @escaping @Sendable (LiveAudioEvent) -> Void
    ) async throws {
        try await start(locale: locale, endpointingPause: endpointingPause, onEvent: onEvent)
    }

    func start(
        locale: Locale,
        endpointingPause: TimeInterval,
        streamPCM16: Bool,
        soundTriggerDetector: (any LiveSoundTriggerDetecting)?,
        onEvent: @escaping @Sendable (LiveAudioEvent) -> Void
    ) async throws {
        try await start(locale: locale, endpointingPause: endpointingPause, streamPCM16: streamPCM16, onEvent: onEvent)
    }
}

// MARK: Pure deterministic speech segmenter & deduplicator

/// Pure state machine driving continuous utterance segmentation, fast endpointing, recognizer
/// renewal, per-segment deduplication (allowing deliberate consecutive identical commands), and
/// self-speech echo rejection. Fully unit-tested offline.
public struct LiveSpeechSegmenter: Equatable, Sendable {
    public var currentSegmentID: UInt64 = 1
    public var currentPartial: String = ""
    public var lastSpeechActivityNanos: UInt64 = 0
    public var lastCommittedSegmentID: UInt64 = 0
    public var muted: Bool = false
    public var outputDucking: Bool = false
    /// Exact normalized sentence currently being spoken aloud by Muster, used as an echo guard.
    public var activeSpokenEchoText: String?
    /// Normalized words already committed in the current recognition task, preventing duplicate
    /// re-emission when Apple's recognizer rewrites punctuation (e.g. "Welcome. es" -> "Welcome.es")
    /// or delivers a cumulative `isFinal` after mute/unmute.
    private var committedWords: [String] = []
    private var lastSeenFullText: String = ""
    private var lastCallbackNanos: UInt64 = 0

    /// Silence between two recognizer callbacks after which shorter text means new speech. A
    /// correction follows the previous callback closely; a person has to stop and speak again.
    private static let freshSpeechGapNanos: UInt64 = 1_000_000_000

    public init() {}

    /// Processes a recognizer callback and returns any emitted partial/final events.
    public mutating func ingestRecognizerTranscript(
        fullText: String,
        isFinal: Bool,
        nowNanos: UInt64
    ) -> [LiveAudioEvent] {
        lastSeenFullText = fullText
        let quietNanos = lastCallbackNanos == 0 || nowNanos < lastCallbackNanos ? 0 : nowNanos - lastCallbackNanos
        lastCallbackNanos = nowNanos
        guard !muted, !outputDucking else { return [] }

        let segmentText = extractCurrentSegment(
            from: fullText, mayBeFresh: !isFinal && quietNanos >= Self.freshSpeechGapNanos
        )
        let trimmed = segmentText.trimmingCharacters(in: .whitespacesAndNewlines)

        // Reject echoes of Muster's own spoken voice output.
        if let echo = activeSpokenEchoText, Self.isSelfEcho(trimmed, spokenOutput: echo) {
            if isFinal {
                committedWords = []
                currentPartial = ""
                currentSegmentID &+= 1
            }
            return []
        }

        guard !trimmed.isEmpty else {
            if isFinal {
                committedWords = []
                currentPartial = ""
                lastSpeechActivityNanos = 0
            }
            return []
        }

        if isFinal {
            return commitCurrentSegment(text: trimmed, fullText: fullText, speechEndNanos: nowNanos, nowNanos: nowNanos, resetPrefix: true)
        }

        if trimmed != currentPartial {
            currentPartial = trimmed
            lastSpeechActivityNanos = nowNanos
            return [.partial(segmentID: currentSegmentID, text: trimmed, monotonicNanos: nowNanos)]
        }
        return []
    }

    /// Adaptive endpointing pause: keeps instant local commands ("Abre Safari", "Para", "Deja de escuchar")
    /// ultra-fast (`pauseSeconds`, e.g. 0.45 s), while giving multi-word conversational instructions
    /// a natural breathing pause (`1.35 s`) so one sentence is never chopped into multiple turns.
    public static func effectiveEndpointingPause(for partial: String, basePause: TimeInterval) -> TimeInterval {
        switch LiveCommandParser.parseFinal(partial, hasActiveTask: false) {
        case .closeLive, .stopTask, .muteMic, .openOrFocusApp, .openURL:
            return basePause
        case .ignored, .teammateInstruction:
            if LiveInstantDriveCommand.parse(partial) != nil {
                return basePause
            }
            return max(basePause, 1.35)
        }
    }

    /// Checks endpointing pause: if the person stopped speaking for at least the effective pause
    /// after producing words, finalizes the segment immediately and advances `segmentID` so a
    /// deliberate identical command spoken next gets a fresh `segmentID` and is accepted.
    public mutating func checkEndpointing(
        nowNanos: UInt64,
        pauseSeconds: TimeInterval,
        currentFullText: String
    ) -> LiveAudioEvent? {
        guard !muted, !outputDucking, !currentPartial.isEmpty, lastSpeechActivityNanos > 0 else {
            return nil
        }
        let needed = Self.effectiveEndpointingPause(for: currentPartial, basePause: pauseSeconds)
        let elapsedSeconds = LiveLatencyTracker.millis(from: lastSpeechActivityNanos, to: nowNanos) / 1_000.0
        guard elapsedSeconds >= needed else { return nil }
        let events = commitCurrentSegment(
            text: currentPartial,
            fullText: currentFullText,
            speechEndNanos: lastSpeechActivityNanos,
            nowNanos: nowNanos,
            resetPrefix: false
        )
        return events.first
    }

    /// Backwards-compatible overload used by unit tests passing length only.
    public mutating func checkEndpointing(
        nowNanos: UInt64,
        pauseSeconds: TimeInterval,
        currentFullTextLength: Int
    ) -> LiveAudioEvent? {
        checkEndpointing(nowNanos: nowNanos, pauseSeconds: pauseSeconds, currentFullText: currentPartial)
    }

    /// Prepares the segmenter for seamless recognizer task renewal without dropping an in-progress utterance.
    public mutating func prepareForRecognizerRenewal(nowNanos: UInt64) -> LiveAudioEvent? {
        var flushed: LiveAudioEvent?
        if !currentPartial.isEmpty, !muted, !outputDucking {
            flushed = commitCurrentSegment(
                text: currentPartial,
                fullText: "",
                speechEndNanos: lastSpeechActivityNanos == 0 ? nowNanos : lastSpeechActivityNanos,
                nowNanos: nowNanos,
                resetPrefix: true
            ).first
        }
        committedWords = []
        lastSeenFullText = ""
        lastCallbackNanos = 0
        currentPartial = ""
        lastSpeechActivityNanos = 0
        return flushed
    }

    /// Deduplicates by `segmentID` while allowing two deliberate consecutive identical commands with distinct segmentIDs.
    public mutating func shouldAcceptFinal(segmentID: UInt64) -> Bool {
        guard segmentID > lastCommittedSegmentID else { return false }
        lastCommittedSegmentID = segmentID
        return true
    }

    /// Clears transient partial state for mute/pause while PRESERVING `committedWords` for the
    /// active cumulative recognition task so a late `isFinal` from the same recognizer task after
    /// unmute can never replay an already-committed (or pre-mute) utterance.
    public mutating func resetForMuteOrPause() {
        if !currentPartial.isEmpty {
            let boundaryText = lastSeenFullText.isEmpty ? currentPartial : lastSeenFullText
            let boundaryWords = Self.normalizedWords(in: boundaryText)
            if boundaryWords.count > committedWords.count {
                committedWords = boundaryWords
            }
        }
        currentPartial = ""
        lastSpeechActivityNanos = 0
    }

    private mutating func commitCurrentSegment(
        text: String,
        fullText: String,
        speechEndNanos: UInt64,
        nowNanos: UInt64,
        resetPrefix: Bool
    ) -> [LiveAudioEvent] {
        let segID = currentSegmentID
        guard segID > lastCommittedSegmentID else { return [] }
        lastCommittedSegmentID = segID
        currentSegmentID &+= 1
        currentPartial = ""
        lastSpeechActivityNanos = 0
        committedWords = resetPrefix ? [] : Self.normalizedWords(in: fullText.isEmpty ? text : fullText)
        return [.final(segmentID: segID, text: text, speechEndNanos: speechEndNanos, transcribedNanos: nowNanos)]
    }

    /// Strips already-committed words from Apple's cumulative transcript.
    /// - Tolerates retroactive punctuation/spacing rewrites (e.g. "Welcome. es" -> "Welcome.es")
    ///   when the cumulative transcript continues the committed prefix.
    /// - Tolerates a corrected word in the committed part ("Pulsa enter" -> "Pulse enter baja"),
    ///   so a command that already ran is never sent again with the next one.
    /// - When Apple's on-device recognizer resets its buffer for a brand-new utterance (no shared
    ///   prefix with `committedWords`), accepts the entire fresh utterance instead of swallowing it!
    ///   `mayBeFresh` (a quiet gap came before) also accepts one that the committed text starts with.
    private mutating func extractCurrentSegment(from fullText: String, mayBeFresh: Bool) -> String {
        guard !committedWords.isEmpty else { return fullText }

        let tokens = Self.rawWordTokens(in: fullText)
        let normTokens = tokens.map { Self.normalizeToken($0.text) }
        let committedJoined = committedWords.joined()
        let fullJoined = normTokens.joined()
        guard !fullJoined.isEmpty else { return "" }

        // Exact replay or minor retroactive shrinkage of the already-committed prefix -> ignore.
        if fullJoined == committedJoined || committedJoined.hasPrefix(fullJoined) {
            // Fewer whole words after a pause: the buffer was reset and the person started again.
            let words = normTokens.filter { !$0.isEmpty }
            if mayBeFresh, words.count < committedWords.count, committedWords.starts(with: words) {
                committedWords = []
                return fullText
            }
            return ""
        }

        // Normal cumulative continuation: `fullJoined` starts with `committedJoined`.
        if fullJoined.hasPrefix(committedJoined) {
            var matchedCount = 0
            var built = ""
            for (idx, word) in normTokens.enumerated() {
                built += word
                if built == committedJoined {
                    matchedCount = idx + 1
                    break
                }
                if built.count > committedJoined.count {
                    matchedCount = min(committedWords.count, normTokens.count)
                    break
                }
            }
            guard matchedCount < tokens.count else { return "" }
            let startIdx = tokens[matchedCount].range.lowerBound
            return String(fullText[startIdx...])
        }

        // The recognizer corrected part of what was committed: follow the correction, and keep only
        // what comes after it.
        if let corrected = Self.correctedPrefixLength(of: committedWords, in: normTokens) {
            committedWords = normTokens.prefix(corrected).filter { !$0.isEmpty }
            return corrected < tokens.count ? String(fullText[tokens[corrected].range.lowerBound...]) : ""
        }

        // Apple's on-device recognizer internally reset `formattedString` for a fresh utterance
        // without firing `isFinal`: clear stale committed prefix and accept the new speech!
        committedWords = []
        return fullText
    }

    /// How many leading `words` are `committed` with small corrections, or `nil` when they are
    /// different speech. Allows one changed letter in five, at most eight, and never a changed
    /// number: "pestaña 2" and "pestaña 3" are two commands.
    private static func correctedPrefixLength(of committed: [String], in words: [String]) -> Int? {
        let target = Array(committed.joined().unicodeScalars)
        let allowed = min(8, max(1, target.count / 5))
        let numbers = committed.flatMap { $0.unicodeScalars.filter(CharacterSet.decimalDigits.contains) }
        var best: (length: Int, distance: Int)?
        var prefix: [Unicode.Scalar] = []
        for (index, word) in words.enumerated() {
            prefix += Array(word.unicodeScalars)
            if prefix.count < target.count - allowed { continue }
            if prefix.count > target.count + allowed { break }
            guard prefix.filter(CharacterSet.decimalDigits.contains) == numbers else { continue }
            let distance = editDistance(prefix, target)
            if distance <= allowed, distance < best?.distance ?? .max { best = (index + 1, distance) }
        }
        return best?.length
    }

    private static func editDistance(_ a: [Unicode.Scalar], _ b: [Unicode.Scalar]) -> Int {
        var row = Array(0...b.count)
        for (i, left) in a.enumerated() {
            var diagonal = row[0]
            row[0] = i + 1
            for (j, right) in b.enumerated() {
                let substitution = diagonal + (left == right ? 0 : 1)
                diagonal = row[j + 1]
                row[j + 1] = min(substitution, row[j] + 1, row[j + 1] + 1)
            }
        }
        return row[b.count]
    }

    private static func rawWordTokens(in text: String) -> [(text: String, range: Range<String.Index>)] {
        var result: [(String, Range<String.Index>)] = []
        var idx = text.startIndex
        while idx < text.endIndex {
            while idx < text.endIndex && text[idx].isWhitespace {
                idx = text.index(after: idx)
            }
            guard idx < text.endIndex else { break }
            let start = idx
            while idx < text.endIndex && !text[idx].isWhitespace {
                idx = text.index(after: idx)
            }
            result.append((String(text[start..<idx]), start..<idx))
        }
        return result
    }

    private static func normalizeToken(_ token: String) -> String {
        token.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init)
            .joined()
    }

    private static func normalizedWords(in text: String) -> [String] {
        rawWordTokens(in: text).map { normalizeToken($0.text) }.filter { !$0.isEmpty }
    }

    /// True if `heard` closely matches Muster's own currently playing spoken sentence.
    public static func isSelfEcho(_ heard: String, spokenOutput: String) -> Bool {
        let a = normalizeForEcho(heard)
        let b = normalizeForEcho(spokenOutput)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        if a.count >= 6, b.contains(a) { return true }
        return false
    }

    private static func normalizeForEcho(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

// MARK: Recovery from a recognizer that fails

/// Decides when a failing recognizer is tried again and when Live says it stopped, instead of
/// opening new recognition tasks forever.
struct LiveSpeechRecovery: Equatable, Sendable {
    private static let maxFailures = 6
    private var failures = 0
    private var stalls = 0

    /// The recognizer works: forget every earlier problem.
    mutating func heardSpeech() { self = Self() }

    /// Wait before the next try after it could not start, or `nil` to give up.
    mutating func retryDelayMs() -> Int? {
        guard failures < Self.maxFailures else { return nil }
        failures += 1
        return min(1_200, 200 * failures)
    }

    /// Wait before replacing a task that ended by itself. One that lived a while is routine (macOS
    /// ends tasks after silence); one that dies at once counts as a failure.
    mutating func delayMs(afterTaskLived seconds: TimeInterval, routine: Int) -> Int? {
        guard seconds < 1 else {
            failures = 0
            return routine
        }
        return retryDelayMs()
    }

    /// How long sound may go without words before the task is replaced. Doubles each time, since
    /// music and noise never become words.
    var stallSeconds: TimeInterval { min(30, 2 * pow(2, Double(stalls))) }
    mutating func stalled() { stalls = min(stalls + 1, 4) }
}

// MARK: Real macOS continuous speech listener (public AVFoundation + Speech APIs)

#if os(macOS)
/// Persistent on-device speech capture for Muster Live using `AVAudioEngine` and `SFSpeechRecognizer`.
/// Keeps the audio engine warm across recognizer renewals with a tiny rolling PCM buffer (~0.4 s)
/// so the start of the next utterance is not clipped when rotating recognition tasks.
/// Stops cleanly on `stop()`, device changes, permission denial, sleep, or lock.
public final class ContinuousSpeechListener: LiveListening, @unchecked Sendable {
    private let lock = NSLock()
    private let engine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var timer: DispatchSourceTimer?
    private var configObserver: NSObjectProtocol?
    private var onEvent: (@Sendable (LiveAudioEvent) -> Void)?
    private var tapInstalled = false
    private var isRunning = false
    private var isRotating = false
    private var consecutiveErrors = 0
    private var locale: Locale = .current
    private var endpointingPause: TimeInterval = 0.45
    private var renewalInterval: TimeInterval = 50
    private var taskStartedAt: Date = .distantPast
    private var lastTranscriptCallbackAt: Date = .distantPast
    private var speechActivityStartedAt: Date?
    private var lastNonSilentAudioAt: Date = .distantPast
    private var recovery = LiveSpeechRecovery()
    private var activeTaskGeneration: UInt64 = 0
    private var latestFullTranscript: String = ""
    private var lastLevelAt: Date = .distantPast
    private var streamPCM16 = false
    private var allowRemoteSpeechFallback = false
    private var pcmConverter: AVAudioConverter?
    private var pcmTargetFormat: AVAudioFormat?
    private var soundTriggerDetector: (any LiveSoundTriggerDetecting)?
    private var segmenter = LiveSpeechSegmenter()
    /// Rolling ring of recent audio buffers (~0.4 s) replayed into a freshly rotated recognition request.
    private var recentBuffers: [AVAudioPCMBuffer] = []
    private let maxBufferedChunks = 16

    public init(renewalInterval: TimeInterval = 50) {
        self.renewalInterval = max(10, renewalInterval)
    }

    public func start(
        locale: Locale,
        endpointingPause: TimeInterval,
        onEvent: @escaping @Sendable (LiveAudioEvent) -> Void
    ) async throws {
        try await start(locale: locale, endpointingPause: endpointingPause, streamPCM16: false, onEvent: onEvent)
    }

    public func start(
        locale: Locale,
        endpointingPause: TimeInterval,
        streamPCM16: Bool,
        onEvent: @escaping @Sendable (LiveAudioEvent) -> Void
    ) async throws {
        try await start(
            locale: locale,
            endpointingPause: endpointingPause,
            streamPCM16: streamPCM16,
            soundTriggerDetector: nil,
            onEvent: onEvent
        )
    }

    public func start(
        locale: Locale,
        endpointingPause: TimeInterval,
        streamPCM16: Bool,
        soundTriggerDetector: (any LiveSoundTriggerDetecting)?,
        onEvent: @escaping @Sendable (LiveAudioEvent) -> Void
    ) async throws {
        stop()
        try await Self.authorize()
        try Task.checkCancellation()

        lock.withLock {
            self.locale = locale
            self.endpointingPause = max(0.15, endpointingPause)
            self.streamPCM16 = streamPCM16
            // Consent to stream PCM16 to the user's chosen Realtime provider NEVER grants implicit
            // consent to upload microphone audio to Apple's remote speech servers: on-device speech
            // recognition is always required unless separately authorized.
            self.allowRemoteSpeechFallback = false
            self.pcmConverter = nil
            self.pcmTargetFormat = nil
            self.soundTriggerDetector = soundTriggerDetector
            self.onEvent = onEvent
            self.segmenter = LiveSpeechSegmenter()
            self.recentBuffers.removeAll()
            self.latestFullTranscript = ""
            self.isRotating = false
            self.consecutiveErrors = 0
            self.recovery = LiveSpeechRecovery()
            self.speechActivityStartedAt = nil
            self.lastNonSilentAudioAt = .distantPast
            self.lastTranscriptCallbackAt = Date()
            self.isRunning = true
        }

        do {
            try startAudioAndRecognizer()
        } catch {
            stop()
            throw error
        }
    }

    public func setMuted(_ muted: Bool) {
        let (oldReq, oldTask, shouldRestartTask) = lock.withLock {
            () -> (SFSpeechAudioBufferRecognitionRequest?, SFSpeechRecognitionTask?, Bool) in
            segmenter.muted = muted
            if muted {
                segmenter.resetForMuteOrPause()
                recentBuffers.removeAll()
                // Invalidate callbacks from the pre-mute recognition task immediately.
                activeTaskGeneration &+= 1
                let req = request
                let t = task
                request = nil
                task = nil
                return (req, t, false)
            } else {
                let needsFresh = isRunning && !isRotating && request == nil
                return (nil, nil, needsFresh)
            }
        }
        oldReq?.endAudio()
        oldTask?.cancel()
        if shouldRestartTask {
            scheduleRecognitionRotation(replayBuffer: false, delayMs: 40)
        }
    }

    public func setOutputDucking(_ active: Bool) {
        lock.withLock {
            segmenter.outputDucking = active
            if active {
                segmenter.resetForMuteOrPause()
                recentBuffers.removeAll()
            }
        }
    }

    public func stop() {
        let (req, recTask, timer, observer, hadTap, triggerDetector) = lock.withLock {
            defer {
                self.isRunning = false
                self.isRotating = false
                self.consecutiveErrors = 0
                self.request = nil
                self.task = nil
                self.timer = nil
                self.configObserver = nil
                self.onEvent = nil
                self.soundTriggerDetector = nil
                self.tapInstalled = false
                self.recentBuffers.removeAll()
                self.segmenter.resetForMuteOrPause()
            }
            return (self.request, self.task, self.timer, self.configObserver, self.tapInstalled, self.soundTriggerDetector)
        }
        triggerDetector?.stop()
        timer?.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if engine.isRunning { engine.stop() }
        if hadTap { engine.inputNode.removeTap(onBus: 0) }
        req?.endAudio()
        recTask?.cancel()
    }

    private func startAudioAndRecognizer() throws {
        let (chosenLocale, allowRemote) = lock.withLock { (locale, allowRemoteSpeechFallback) }
        guard let rec = SFSpeechRecognizer(locale: chosenLocale) ?? SFSpeechRecognizer(),
              rec.isAvailable else {
            throw CallError.unavailable
        }
        // Local-first privacy guarantee (ADR 0060): NEVER silently upload microphone audio to
        // Apple's remote speech servers when on-device recognition is unavailable.
        if !allowRemote && !rec.supportsOnDeviceRecognition {
            throw CallError.onDeviceSpeechUnavailable
        }
        lock.withLock { self.recognizer = rec }

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw CallError.unavailable
        }

        // Observe macOS audio hardware / route changes (e.g. headphones plugged/unplugged).
        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            let callback = self.lock.withLock { self.isRunning ? self.onEvent : nil }
            callback?(.interrupted(reason: "Audio input device changed."))
            self.stop()
        }
        lock.withLock { self.configObserver = observer }

        // Start optional local SoundAnalysis trigger detector on the same audio format.
        let triggerDetector = lock.withLock { soundTriggerDetector }
        if let triggerDetector {
            try? triggerDetector.start(format: format) { [weak self] detection in
                guard let self else { return }
                let callback = self.lock.withLock {
                    (self.isRunning && !self.segmenter.muted && !self.segmenter.outputDucking) ? self.onEvent : nil
                }
                callback?(.triggerDetected(detection))
            }
        }

        // Install audio tap and start AVAudioEngine FIRST (matching Call.swift) so the first
        // SFSpeechRecognitionTask receives live audio immediately without stalling.
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, when in
            guard let self else { return }
            let (active, muted, ducked, req, callback, detector) = self.lock.withLock {
                (self.isRunning, self.segmenter.muted, self.segmenter.outputDucking, self.request, self.onEvent, self.soundTriggerDetector)
            }
            guard active else { return }
            if muted || ducked {
                self.reportLevel(0, to: callback)
                return
            }
            if let copy = Self.copyBuffer(buffer) {
                self.lock.withLock {
                    self.recentBuffers.append(copy)
                    if self.recentBuffers.count > self.maxBufferedChunks {
                        self.recentBuffers.removeFirst(self.recentBuffers.count - self.maxBufferedChunks)
                    }
                }
            }
            req?.append(buffer)
            detector?.analyze(buffer: buffer, at: when)
            let loudness = SpeechListener.loudness(of: buffer)
            if loudness >= 0.035 {
                let now = Date()
                self.lock.withLock {
                    self.lastNonSilentAudioAt = now
                    if self.speechActivityStartedAt == nil {
                        self.speechActivityStartedAt = now
                    }
                }
            } else {
                let now = Date()
                self.lock.withLock {
                    if let started = self.speechActivityStartedAt,
                       now.timeIntervalSince(self.lastNonSilentAudioAt) > 0.7,
                       now.timeIntervalSince(started) > 0.7 {
                        self.speechActivityStartedAt = nil
                    }
                }
            }
            self.reportLevel(loudness, to: callback)
            if let callback, let pcm = self.convertToPCM16IfStreaming(buffer) {
                callback(.pcm16Audio(pcm, sampleRate: 16_000))
            }
        }
        lock.withLock { tapInstalled = true }
        engine.prepare()
        try engine.start()

        try openFreshRecognitionTask(using: rec, replayBuffer: false)

        let pollTimer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        pollTimer.schedule(deadline: .now() + 0.05, repeating: 0.05)
        pollTimer.setEventHandler { [weak self] in
            self?.tick()
        }
        lock.withLock { self.timer = pollTimer }
        pollTimer.resume()
    }

    private func openFreshRecognitionTask(using rec: SFSpeechRecognizer, replayBuffer: Bool) throws {
        let allowRemote = lock.withLock { allowRemoteSpeechFallback }
        if !allowRemote && !rec.supportsOnDeviceRecognition {
            throw CallError.onDeviceSpeechUnavailable
        }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if !allowRemote || rec.supportsOnDeviceRecognition {
            req.requiresOnDeviceRecognition = true
        }

        let (buffered, taskGen): ([AVAudioPCMBuffer], UInt64) = lock.withLock {
            self.activeTaskGeneration &+= 1
            let now = Date()
            self.taskStartedAt = now
            self.lastTranscriptCallbackAt = now
            self.speechActivityStartedAt = nil
            self.latestFullTranscript = ""
            if !replayBuffer {
                self.recentBuffers.removeAll()
            }
            return (replayBuffer ? self.recentBuffers : [], self.activeTaskGeneration)
        }

        // Start recognitionTask BEFORE publishing `self.request = req` to the audio tap so live
        // PCM buffers never arrive on an unattached SFSpeechAudioBufferRecognitionRequest.
        let newTask = rec.recognitionTask(with: req) { [weak self] result, error in
            guard let self else { return }
            let now = LiveLatencyTracker.monotonicNanos()
            let nowDate = Date()
            if let result {
                let text = result.bestTranscription.formattedString
                let (events, callback, isCurrentTask) = self.lock.withLock { () -> ([LiveAudioEvent], (@Sendable (LiveAudioEvent) -> Void)?, Bool) in
                    guard self.isRunning, self.activeTaskGeneration == taskGen else { return ([], nil, false) }
                    self.consecutiveErrors = 0
                    if !text.isEmpty { self.recovery.heardSpeech() }
                    self.lastTranscriptCallbackAt = nowDate
                    self.speechActivityStartedAt = nil
                    self.latestFullTranscript = text
                    let emitted = self.segmenter.ingestRecognizerTranscript(
                        fullText: text, isFinal: result.isFinal, nowNanos: now
                    )
                    return (emitted, self.onEvent, true)
                }
                guard isCurrentTask else { return }
                if let callback {
                    for ev in events { callback(ev) }
                }
                if result.isFinal {
                    self.scheduleRecognitionRotation(replayBuffer: false, delayMs: 80)
                }
            } else if let error {
                let (running, callback, isCurrentTask, errCount) = self.lock.withLock { () -> (Bool, (@Sendable (LiveAudioEvent) -> Void)?, Bool, Int) in
                    guard self.isRunning, self.activeTaskGeneration == taskGen else { return (false, nil, false, 0) }
                    self.consecutiveErrors += 1
                    return (true, self.onEvent, true, self.consecutiveErrors)
                }
                guard running, isCurrentTask else { return }
                if Self.isRecoverableSpeechError(error) || errCount <= 4 {
                    self.replaceEndedTask(replayBuffer: false, routineDelayMs: 180)
                } else {
                    callback?(.error(error.localizedDescription))
                }
            }
        }

        for chunk in buffered {
            req.append(chunk)
        }

        lock.withLock {
            guard self.isRunning, self.activeTaskGeneration == taskGen else {
                newTask.cancel()
                return
            }
            self.task = newTask
            self.request = req
        }
    }

    private static func isRecoverableSpeechError(_ error: Error) -> Bool {
        let nsError = error as NSError
        // Apple Speech / LocalSpeechRecognition benign silence, cancel, and retry codes.
        if nsError.domain == "kAFAssistantErrorDomain", [203, 209, 216, 301, 1110, 1101].contains(nsError.code) {
            return true
        }
        if nsError.domain == "kLSRErrorDomain" {
            return true
        }
        let lower = error.localizedDescription.lowercased()
        return lower.contains("no speech")
            || lower.contains("cancel")
            || lower.contains("retry")
            || lower.contains("timed out")
            || lower.contains("timeout")
    }

    /// Opens a new task after one ended by itself, or gives up when they keep dying at once.
    private func replaceEndedTask(replayBuffer: Bool, routineDelayMs: Int) {
        let delay = lock.withLock {
            recovery.delayMs(afterTaskLived: Date().timeIntervalSince(taskStartedAt), routine: routineDelayMs)
        }
        if let delay {
            scheduleRecognitionRotation(replayBuffer: replayBuffer, delayMs: delay)
        } else {
            giveUpOnSpeech()
        }
    }

    /// Tries again after the recognizer could not start, or gives up.
    private func retryRotation(replayBuffer: Bool) {
        if let delay = lock.withLock({ recovery.retryDelayMs() }) {
            scheduleRecognitionRotation(replayBuffer: replayBuffer, delayMs: delay)
        } else {
            giveUpOnSpeech()
        }
    }

    private func giveUpOnSpeech() {
        let callback = lock.withLock { isRunning ? onEvent : nil }
        callback?(.error("Speech recognition stopped working. Start Live again."))
        stop()
    }

    /// Rotates `SFSpeechRecognitionTask` on a dedicated serial queue with a short cooldown after
    /// cancelling the previous task so macOS Speech daemon finishes teardown cleanly without
    /// rejecting the next recognition task.
    private func scheduleRecognitionRotation(replayBuffer: Bool, delayMs: Int) {
        let (shouldProceed, oldReq, oldTask, flushed, callback) = lock.withLock {
            () -> (Bool, SFSpeechAudioBufferRecognitionRequest?, SFSpeechRecognitionTask?, LiveAudioEvent?, (@Sendable (LiveAudioEvent) -> Void)?) in
            guard self.isRunning, !self.isRotating else { return (false, nil, nil, nil, nil) }
            self.isRotating = true
            self.activeTaskGeneration &+= 1
            let event = self.segmenter.prepareForRecognizerRenewal(nowNanos: LiveLatencyTracker.monotonicNanos())
            let req = self.request
            let t = self.task
            self.request = nil
            self.task = nil
            return (true, req, t, event, self.onEvent)
        }
        guard shouldProceed else { return }
        if let flushed, let callback { callback(flushed) }
        oldReq?.endAudio()
        oldTask?.cancel()

        // Open the replacement SFSpeechRecognitionTask on the main queue after teardown so
        // Speech.framework's default main OperationQueue delivers results reliably.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(max(40, delayMs))) { [weak self] in
            guard let self else { return }
            let (running, chosenLocale) = self.lock.withLock { () -> (Bool, Locale) in
                self.isRotating = false
                return (self.isRunning, self.locale)
            }
            guard running else { return }
            let freshRecognizer = SFSpeechRecognizer(locale: chosenLocale) ?? SFSpeechRecognizer()
            guard let rec = freshRecognizer, rec.isAvailable else {
                self.retryRotation(replayBuffer: replayBuffer)
                return
            }
            self.lock.withLock { self.recognizer = rec }
            do {
                try self.openFreshRecognitionTask(using: rec, replayBuffer: replayBuffer)
            } catch {
                self.retryRotation(replayBuffer: replayBuffer)
            }
        }
    }

    private func tick() {
        let nowNanos = LiveLatencyTracker.monotonicNanos()
        let nowDate = Date()
        let (emitted, shouldRenew, taskEnded, stalled, callback) = lock.withLock {
            () -> (LiveAudioEvent?, Bool, Bool, Bool, (@Sendable (LiveAudioEvent) -> Void)?) in
            guard self.isRunning, !self.isRotating else { return (nil, false, false, false, nil) }
            let finalized = self.segmenter.checkEndpointing(
                nowNanos: nowNanos,
                pauseSeconds: self.endpointingPause,
                currentFullText: self.latestFullTranscript
            )
            let dueRenewal = nowDate.timeIntervalSince(self.taskStartedAt) >= self.renewalInterval
            // Self-heal immediately if the recognition task finished/cancelled silently or became nil,
            // OR if active human speech is arriving on the mic for a while with zero recognizer callbacks.
            let missingOrFinishedTask: Bool = {
                guard !self.segmenter.muted else { return false }
                if self.request == nil || self.task == nil { return true }
                if let state = self.task?.state, state == .completed || state == .canceling { return true }
                return false
            }()
            let stalledDuringSpeech: Bool = {
                guard !self.segmenter.muted, !self.segmenter.outputDucking,
                      let speechStart = self.speechActivityStartedAt else { return false }
                let speakingRecently = nowDate.timeIntervalSince(self.lastNonSilentAudioAt) <= 0.6
                let patience = self.recovery.stallSeconds
                let spokeLongEnough = nowDate.timeIntervalSince(speechStart) >= patience
                let noRecentTranscript = nowDate.timeIntervalSince(self.lastTranscriptCallbackAt) >= patience
                return speakingRecently && spokeLongEnough && noRecentTranscript
            }()
            if stalledDuringSpeech { self.recovery.stalled() }
            return (finalized, dueRenewal, missingOrFinishedTask, stalledDuringSpeech, self.onEvent)
        }
        if let emitted, let callback {
            callback(emitted)
        }
        if taskEnded {
            replaceEndedTask(replayBuffer: true, routineDelayMs: 80)
        } else if stalled {
            scheduleRecognitionRotation(replayBuffer: true, delayMs: 80)
        } else if shouldRenew {
            scheduleRecognitionRotation(replayBuffer: true, delayMs: 120)
        }
    }

    private func reportLevel(_ loudness: Double, to callback: (@Sendable (LiveAudioEvent) -> Void)?) {
        guard let callback else { return }
        let due = lock.withLock { () -> Bool in
            let now = Date()
            guard now.timeIntervalSince(lastLevelAt) >= 0.08 else { return false }
            lastLevelAt = now
            return true
        }
        if due { callback(.level(loudness)) }
    }

    /// Converts an input `AVAudioPCMBuffer` to mono 16 kHz Int16 PCM ONLY when `streamPCM16` is
    /// enabled and the mic is unmuted and not ducked. Ephemeral: never written to disk.
    private func convertToPCM16IfStreaming(_ buffer: AVAudioPCMBuffer) -> Data? {
        let (converter, targetFormat): (AVAudioConverter?, AVAudioFormat?) = lock.withLock {
            guard self.isRunning, self.streamPCM16, !self.segmenter.muted, !self.segmenter.outputDucking else {
                return (nil, nil)
            }
            if self.pcmTargetFormat == nil {
                self.pcmTargetFormat = AVAudioFormat(
                    commonFormat: .pcmFormatInt16,
                    sampleRate: 16_000,
                    channels: 1,
                    interleaved: true
                )
            }
            guard let target = self.pcmTargetFormat else { return (nil, nil) }
            if self.pcmConverter == nil || self.pcmConverter?.inputFormat != buffer.format {
                self.pcmConverter = AVAudioConverter(from: buffer.format, to: target)
            }
            return (self.pcmConverter, target)
        }
        guard let converter, let targetFormat else { return nil }
        let ratio = targetFormat.sampleRate / max(1, buffer.format.sampleRate)
        let outCapacity = max(1, AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64)
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
            return nil
        }
        // `convert` calls the block before it returns, on this thread. Swift 6.3 checks it as
        // @Sendable all the same, so both have to say that nothing else touches them.
        nonisolated(unsafe) var consumed = false
        nonisolated(unsafe) let input = buffer
        var error: NSError?
        converter.convert(to: outBuffer, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return input
        }
        guard error == nil, outBuffer.frameLength > 0, let channelData = outBuffer.int16ChannelData else {
            return nil
        }
        return Data(bytes: channelData[0], count: Int(outBuffer.frameLength) * MemoryLayout<Int16>.size)
    }

    private static func copyBuffer(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else {
            return nil
        }
        copy.frameLength = buffer.frameLength
        if let src = buffer.floatChannelData, let dst = copy.floatChannelData {
            for ch in 0..<Int(buffer.format.channelCount) {
                memcpy(dst[ch], src[ch], Int(buffer.frameLength) * MemoryLayout<Float>.size)
            }
        }
        return copy
    }

    private static func authorize() async throws {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .audio) else {
                throw CallError.notAllowed("the microphone")
            }
        default:
            throw CallError.notAllowed("the microphone")
        }
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: break
        case .notDetermined:
            let status = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
            guard status == .authorized else {
                throw CallError.notAllowed("speech recognition")
            }
        default:
            throw CallError.notAllowed("speech recognition")
        }
    }
}
#endif
