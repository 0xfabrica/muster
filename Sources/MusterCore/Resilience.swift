import Foundation

/// What went wrong with a model call, in terms of what to do about it. Read from the provider's
/// status and wording, and from URL errors, once, so the harness and the interface never parse
/// error text again.
public enum ProviderProblem: Equatable, Sendable {
    case unauthorized
    case rateLimited
    case overloaded
    case contextTooLong
    case badModel
    case offline
    case timedOut
    case other

    public init(_ error: Error) {
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
                 .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed:
                self = .offline
            case .timedOut:
                self = .timedOut
            default:
                self = .other
            }
            return
        }
        guard let error = error as? ProviderError else { self = .other; return }
        switch error {
        case let .http(status, body):
            let text = body.lowercased()
            if Self.overflowWords.contains(where: text.contains) {
                self = .contextTooLong
            } else {
                switch status {
                case 401, 403: self = .unauthorized
                case 404: self = .badModel
                case 400 where text.contains("model") && [
                    "not found", "does not exist", "not available", "unsupported", "unknown model", "invalid model",
                ].contains(where: text.contains):
                    self = .badModel
                case 408: self = .timedOut
                case 413: self = .contextTooLong
                case 429: self = .rateLimited
                case 500...599: self = .overloaded
                default: self = .other
                }
            }
        case let .stream(message):
            self = Self.overflowWords.contains(where: message.lowercased().contains) ? .contextTooLong : .other
        case .invalidResponse:
            self = .other
        }
    }

    private static let overflowWords = [
        "context_length_exceeded", "maximum context length", "context length", "context window",
        "too many tokens", "prompt is too long", "input is too long",
    ]

    /// Likely gone in a few seconds: worth trying again without asking anyone.
    public var isPassing: Bool {
        switch self {
        case .rateLimited, .overloaded, .offline, .timedOut: true
        case .unauthorized, .contextTooLong, .badModel, .other: false
        }
    }

    /// What the person sees, with the next step when there is one.
    public func message(provider: String, model: String, detail: String) -> String {
        switch self {
        case .unauthorized:
            "\(provider) refused the key. Check it in Settings (⌘,) → Brains."
        case .rateLimited:
            "\(provider) is limiting requests right now. Try again in a minute."
        case .overloaded:
            "\(provider) is having trouble at the moment. Try again shortly."
        case .contextTooLong:
            "This conversation is too long for \(model). Clear it from the … menu or start a new one."
        case .badModel:
            "\(provider) doesn't offer \(model) with this sign-in. Pick another in this teammate's settings; a model your plan leaves out needs an API key."
        case .offline:
            "Couldn't reach \(provider). Check your internet connection."
        case .timedOut:
            "\(provider) took too long to answer. Try again."
        case .other:
            detail
        }
    }
}

/// Bounded text for the model: the start and the end of long output, and exactly how much of the
/// middle was left out. Errors and summaries tend to sit at the end, so a head cut alone loses them.
public enum Retention {
    public static func headTail(_ text: String, limit: Int) -> String {
        guard text.count > limit, limit > 0 else { return text }
        let half = limit / 2
        let head = text.prefix(half)
        let tail = text.suffix(limit - half)
        let omitted = text.count - head.count - tail.count
        return "\(head)\n[… \(omitted) characters left out …]\n\(tail)"
    }
}
