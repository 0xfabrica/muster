import Foundation

/// A file named in a message. A path becomes a link only when it names a file that is really
/// there inside the teammate's own folder or project, so a reply can point at its work and
/// nothing else on the Mac.
public enum FileLink {
    public static let scheme = "muster-file"

    /// A path with at least one folder and a file name with an extension. Absolute paths start
    /// with `/`; relative ones may start with `./` or `../`.
    private static let pattern = #"(?<![\w./-])(?:/|\.{0,2}/)?(?:[A-Za-z0-9._-]+/)+[A-Za-z0-9._-]+\.[A-Za-z0-9]{1,10}(?![A-Za-z0-9])"#

    /// Where the paths sit in a piece of text, in order.
    public static func ranges(in text: String) -> [Range<String.Index>] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text)
        }
    }

    /// The file a token names under `root`, when it exists and sits inside `root`.
    public static func file(for token: String, in root: URL) -> URL? {
        var token = token
        while let last = token.last, ".,;:!?)]}'\"".contains(last) { token.removeLast() }
        guard !token.isEmpty else { return nil }
        let root = root.resolvingSymlinksInPath().standardizedFileURL
        let candidate = token.hasPrefix("/")
            ? URL(fileURLWithPath: token)
            : root.appendingPathComponent(token)
        let file = candidate.resolvingSymlinksInPath().standardizedFileURL
        let rootPath = root.path.hasSuffix("/") ? String(root.path.dropLast()) : root.path
        guard file.path.hasPrefix(rootPath + "/") else { return nil }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder), !isFolder.boolValue else {
            return nil
        }
        return file
    }

    /// A `muster-file:` address for a file the person can open in place.
    public static func url(for file: URL) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.path = file.standardizedFileURL.path
        return components.url
    }

    /// The file behind a `muster-file:` address.
    public static func file(at link: URL) -> URL? {
        guard link.scheme == scheme, !link.path.isEmpty else { return nil }
        return URL(fileURLWithPath: link.path)
    }
}
