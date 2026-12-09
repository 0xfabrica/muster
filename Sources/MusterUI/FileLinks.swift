import Foundation
import MusterCore
import SwiftUI

/// Caches `FileLink.file(for:in:)` lookups per `(root, token)` so opening or switching between
/// code-heavy chats avoids repeating hundreds of synchronous `realpath` / `stat` syscalls.
@MainActor
private enum FileLinkCache {
    private final class Entry {
        let url: URL?
        init(_ url: URL?) { self.url = url }
    }

    private static let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 2_000
        return cache
    }()

    static func resolvedURL(for token: String, in root: URL) -> URL? {
        let key = (root.path + "\u{0}" + token) as NSString
        if let hit = cache.object(forKey: key) { return hit.url }
        let link = FileLink.file(for: token, in: root).flatMap(FileLink.url(for:))
        cache.setObject(Entry(link), forKey: key)
        return link
    }
}

extension AttributedString {
    /// Makes the file paths in the plain runs links that open in place. Mentions and web links
    /// keep their own destination.
    @MainActor
    func linkingFiles(in root: URL?) -> AttributedString {
        guard let root else { return self }
        var result = AttributedString()
        for run in runs {
            var piece = AttributedString(self[run.range])
            if run.link == nil { piece.linkFiles(in: root) }
            result.append(piece)
        }
        return result
    }
}

private extension AttributedString {
    @MainActor
    mutating func linkFiles(in root: URL) {
        let text = String(characters)
        // Fast path: plain prose without slashes or dots cannot contain a relative file path.
        guard text.contains("/") || text.contains(".") else { return }
        for range in FileLink.ranges(in: text) {
            guard let link = FileLinkCache.resolvedURL(for: String(text[range]), in: root),
                  let lower = AttributedString.Index(range.lowerBound, within: self),
                  let upper = AttributedString.Index(range.upperBound, within: self)
            else { continue }
            self[lower..<upper].link = link
            self[lower..<upper].foregroundColor = Theme.fileLink
            self[lower..<upper].underlineStyle = Text.LineStyle(pattern: .solid, color: Theme.fileLink.opacity(0.35))
        }
    }
}

/// The file a message points at, ready to show in place.
struct PreviewedFile: Identifiable {
    let url: URL
    var id: String { url.path }
}
