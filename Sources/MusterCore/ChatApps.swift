import Foundation

/// What every chat app does the same way: the code the person sends to pair, and the line that
/// confirms it.
enum ChatAppPairing {
    /// A refused token: listening stops until the person connects again.
    struct Gone: Error {}

    static func code() -> String { String(format: "%06d", Int.random(in: 0..<1_000_000)) }

    static func paired(to agent: Agent?) -> String {
        "Paired. Messages here go to \(agent?.name ?? "your teammate") in Muster, while it is open."
    }
}
