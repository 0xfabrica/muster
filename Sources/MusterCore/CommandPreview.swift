import Foundation

/// A short diagnostic for the transcript. The reader always receives the original stored output.
public struct CommandPreview: Sendable {
    public let diagnostic: String?
    public let tail: String

    public init(_ output: String) {
        let lines = output.split(whereSeparator: \.isNewline)
        let firstError = lines.first { line in
            line.localizedCaseInsensitiveContains("error:") || line.hasPrefix("✘") || line.hasPrefix("FAILED ")
        }
        diagnostic = (firstError ?? lines.last).map { String($0.prefix(300)) }
        tail = lines.suffix(8).map { String($0.prefix(512)) }.joined(separator: "\n")
    }
}
