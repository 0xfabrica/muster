import AppKit
import ImageIO
import MusterCore
import SwiftUI

/// Bounded `NSCache`-backed caches for parsed Markdown blocks, styled inline runs, syntax-highlighted
/// code, single-`Text` unified diffs, line-number gutters, and downsampled local image thumbnails.
/// Using `NSCache` prevents full-cache thrashing when switching between busy teammates.
@MainActor
enum RenderCache {
    private final class Box<T> {
        let value: T
        init(_ value: T) { self.value = value }
    }

    private static let parsed: NSCache<NSString, Box<[RichBlock]>> = {
        let cache = NSCache<NSString, Box<[RichBlock]>>()
        cache.countLimit = 1_500
        return cache
    }()

    private static let styled: NSCache<NSString, Box<AttributedString>> = {
        let cache = NSCache<NSString, Box<AttributedString>>()
        cache.countLimit = 4_000
        return cache
    }()

    private static let highlightedCode: NSCache<NSString, Box<AttributedString>> = {
        let cache = NSCache<NSString, Box<AttributedString>>()
        cache.countLimit = 1_000
        return cache
    }()

    private static let lineNumberCache: NSCache<NSNumber, NSString> = {
        let cache = NSCache<NSNumber, NSString>()
        cache.countLimit = 128
        return cache
    }()

    private static let localImageCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 64
        return cache
    }()

    static func blocks(_ text: String) -> [RichBlock] {
        let key = text as NSString
        if let hit = parsed.object(forKey: key) { return hit.value }
        let blocks = RichBlock.parse(text)
        parsed.setObject(Box(blocks), forKey: key)
        return blocks
    }

    /// `key` tells apart the same text styled differently (which names are mentions).
    static func inline(_ text: String, key: String, _ make: () -> AttributedString) -> AttributedString {
        let cacheKey = (key + "\u{0}" + text) as NSString
        if let hit = styled.object(forKey: cacheKey) { return hit.value }
        let string = make()
        styled.setObject(Box(string), forKey: cacheKey)
        return string
    }

    static func code(_ text: String, language: String?, _ make: () -> AttributedString) -> AttributedString {
        let cacheKey = ((language ?? "") + "\u{0}" + text) as NSString
        if let hit = highlightedCode.object(forKey: cacheKey) { return hit.value }
        let string = make()
        highlightedCode.setObject(Box(string), forKey: cacheKey)
        return string
    }

    /// Renders a unified diff as ONE attributed string with per-line foreground & background
    /// tints so even huge diffs cost a single SwiftUI `Text` node instead of N row views.
    /// `washed` tints behind the words too, for wrapped lines, which `DiffBands` cannot place.
    static func diff(_ code: String, washed: Bool) -> AttributedString {
        self.code(code, language: "diff\u{1}styled\(washed)") {
            var string = AttributedString(code)
            string.foregroundColor = Theme.code(.plain)
            var start = code.startIndex
            while start < code.endIndex {
                let end = code[start...].firstIndex(of: "\n") ?? code.endIndex
                let line = code[start..<end]
                if let lower = AttributedString.Index(start, within: string),
                   let upper = AttributedString.Index(end, within: string) {
                    if line.hasPrefix("+") && !line.hasPrefix("+++") {
                        string[lower..<upper].foregroundColor = Theme.added
                        if washed { string[lower..<upper].backgroundColor = Theme.added.opacity(Theme.Render.diffWash) }
                    } else if line.hasPrefix("-") && !line.hasPrefix("---") {
                        string[lower..<upper].foregroundColor = Theme.removed
                        if washed { string[lower..<upper].backgroundColor = Theme.removed.opacity(Theme.Render.diffWash) }
                    } else if line.hasPrefix("@@") {
                        string[lower..<upper].foregroundColor = Theme.code(.type)
                        if washed { string[lower..<upper].backgroundColor = Theme.tint(.sky).opacity(Theme.Render.diffWash) }
                    } else if line.hasPrefix("+++") || line.hasPrefix("---") {
                        string[lower..<upper].foregroundColor = Theme.tertiary
                    }
                }
                start = end < code.endIndex ? code.index(after: end) : end
            }
            return string
        }
    }

    /// Replies holding a table, code or media: those have frames of their own, so the reply sits on
    /// the canvas and its edges line up with the cards around it.
    static func isFramed(_ text: String) -> Bool {
        blocks(text).contains { block in
            switch block {
            case .table, .code, .media: true
            default: false
            }
        }
    }

    private static let toolResults: NSCache<NSString, Box<ToolResult>> = {
        let cache = NSCache<NSString, Box<ToolResult>>()
        cache.countLimit = 300
        return cache
    }()

    static func toolResult(_ output: String) -> ToolResult {
        if let hit = toolResults.object(forKey: output as NSString) { return hit.value }
        let result = ToolResult(output)
        toolResults.setObject(Box(result), forKey: output as NSString)
        return result
    }

    private static let pageHeights: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 200
        return cache
    }()

    /// Kept so a preview scrolled away and back does not change height again.
    static func pageHeight(_ html: String) -> CGFloat? {
        pageHeights.object(forKey: html as NSString).map { CGFloat($0.doubleValue) }
    }

    static func setPageHeight(_ height: CGFloat, for html: String) {
        pageHeights.setObject(NSNumber(value: Double(height)), forKey: html as NSString)
    }

    static func lineNumbers(count: Int) -> String {
        let key = NSNumber(value: count)
        if let hit = lineNumberCache.object(forKey: key) { return hit as String }
        let value = (1...max(1, count)).map(String.init).joined(separator: "\n")
        lineNumberCache.setObject(value as NSString, forKey: key)
        return value
    }

    static func cachedLocalImage(for url: URL) -> NSImage? {
        localImageCache.object(forKey: imageKey(url))
    }

    static func storeLocalImage(_ image: NSImage, for url: URL) {
        localImageCache.setObject(image, forKey: imageKey(url))
    }

    /// By when it changed too: a teammate that makes a file again must not leave the old one showing.
    private static func imageKey(_ url: URL) -> NSString {
        let changed = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
        return "\(url.standardizedFileURL.path)\u{0}\(changed?.timeIntervalSince1970 ?? 0)" as NSString
    }

    /// Downsamples a local image off the main thread using ImageIO so 4K renders stay lightweight.
    nonisolated static func decodeThumbnail(at url: URL, maxPixelSize: CGFloat) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return NSImage(contentsOf: url)
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}
