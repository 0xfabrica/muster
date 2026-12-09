import SwiftUI

/// An @mention in a reply links to the teammate it names.
enum TeammateLink {
    static func url(for id: UUID) -> URL { URL(string: "muster://teammate/\(id.uuidString)")! }

    static func teammate(in url: URL) -> UUID? {
        guard url.scheme == "muster", url.host == "teammate" else { return nil }
        return UUID(uuidString: url.lastPathComponent)
    }
}
