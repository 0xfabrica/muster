import Foundation
#if os(macOS)
import os
#endif

/// The latest things that went wrong, for a bug report: never a key, a token or what anyone
/// wrote, only where it happened and what the service or the Mac said. Kept in memory and copied
/// into Help ▸ Copy Diagnostics; the system log gets the same entries with the text kept private.
public struct DiagnosticLog: Sendable {
    public enum Area: String, Sendable {
        case storage, provider, connector, signIn = "sign-in", mail, chatApp = "chat-app"
    }

    public struct Entry: Sendable, Equatable {
        public let date: Date
        public let area: Area
        public let message: String
    }

    public private(set) var entries: [Entry] = []
    let limit: Int

    public init(limit: Int = 200) {
        self.limit = limit
    }

    #if os(macOS)
    private static let logger = Logger(subsystem: "app.muster.Muster", category: "problems")
    #endif

    public mutating func record(_ area: Area, _ message: String, at date: Date = .now) {
        entries.append(Entry(date: date, area: area, message: message))
        if entries.count > limit { entries.removeFirst(entries.count - limit) }
        // A service's own error can quote the key it was handed; the clipboard report keeps the
        // text, the system log keeps only where and when.
        #if os(macOS)
        Self.logger.error("\(area.rawValue, privacy: .public): \(message, privacy: .private)")
        #endif
    }
}
