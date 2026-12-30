import Foundation
import Testing

/// `on ? color : .clear` fades through dark gray (`.clear` is transparent black), which blinked under
/// a moving pointer all over the app. `Color.shown(when:)` is the way to show and hide a color.
@Test func noColorFadesToClear() throws {
    let views = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/MusterUI")
    // A choice has a space before its colon; a named argument (`fallback: .clear`) does not.
    let choice = try Regex(#"(\?|(^|\s):)\s*(Color)?\.clear\b"#)
    let files = try #require(FileManager.default.enumerator(at: views, includingPropertiesForKeys: nil))
    var read = 0
    var found: [String] = []
    for case let file as URL in files where file.pathExtension == "swift" {
        read += 1
        let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
        for (index, line) in lines.enumerated() where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
            if line.contains(choice) { found.append("\(file.lastPathComponent):\(index + 1)") }
        }
    }
    #expect(read > 50)
    #expect(found.isEmpty, "Use Color.shown(when:) instead of .clear")
}
