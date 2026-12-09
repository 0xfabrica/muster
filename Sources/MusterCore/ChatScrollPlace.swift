import Foundation

/// Session-only reading place of a teammate or room conversation: either pinned to the latest
/// message, or anchored to the topmost visible message ID so switching back restores the exact spot.
public struct ChatScrollPlace: Equatable, Sendable {
    public var topMessageID: UUID?
    public var atBottom: Bool
    /// How many rows were shown when the person left, so expanded "Show earlier" history stays open.
    public var shownCount: Int

    public init(topMessageID: UUID? = nil, atBottom: Bool = true, shownCount: Int = 0) {
        self.topMessageID = topMessageID
        self.atBottom = atBottom
        self.shownCount = shownCount
    }

    public static let bottom = ChatScrollPlace(topMessageID: nil, atBottom: true, shownCount: 0)
}
