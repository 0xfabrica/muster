import Foundation
import MusterCore
import Testing

@Suite("Files named in messages")
struct FileLinkTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    init() throws {
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("docs/specs"), withIntermediateDirectories: true
        )
        try "text".write(to: root.appendingPathComponent("docs/specs/plan-unificado.md"), atomically: true, encoding: .utf8)
        try "outside".write(to: root.deletingLastPathComponent().appendingPathComponent("outside.md"), atomically: true, encoding: .utf8)
    }

    @Test func aPathInTheTextIsFound() {
        let text = "He actualizado docs/specs/2026-11-09-plan-unificado.md para que todo parta de esta tesis."
        let ranges = FileLink.ranges(in: text)
        #expect(ranges.map { String(text[$0]) } == ["docs/specs/2026-11-09-plan-unificado.md"])
    }

    @Test func onlyFilesInsideTheRootAreLinked() throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("docs/specs"), withIntermediateDirectories: true)
        try "text".write(
            to: root.appendingPathComponent("docs/specs/2026-11-09-plan-unificado.md"), atomically: true, encoding: .utf8
        )
        let inside = FileLink.file(for: "docs/specs/2026-11-09-plan-unificado.md", in: root)
        #expect(inside?.path == root.appendingPathComponent("docs/specs/2026-11-09-plan-unificado.md").path)
        // A sentence's full stop is not part of the name.
        #expect(FileLink.file(for: "docs/specs/2026-11-09-plan-unificado.md.", in: root) != nil)
        // Outside, missing, and a folder are not files a message can point at.
        #expect(FileLink.file(for: "../outside.md", in: root) == nil)
        #expect(FileLink.file(for: "docs/specs/missing.md", in: root) == nil)
        #expect(FileLink.file(for: "docs", in: root) == nil)
        let outside = root.deletingLastPathComponent().appendingPathComponent("outside.md")
        #expect(FileLink.file(for: outside.path, in: root) == nil)
    }

    @Test func aLinkRoundTripsToItsFile() throws {
        let file = try #require(FileLink.file(for: "docs/specs/plan-unificado.md", in: root))
        let link = try #require(FileLink.url(for: file))
        #expect(link.scheme == FileLink.scheme)
        #expect(FileLink.file(at: link)?.path == file.path)
        #expect(FileLink.file(at: URL(string: "https://example.com/a.md")!) == nil)
    }

    @Test func wordsThatAreNotPathsStayWords() {
        #expect(FileLink.ranges(in: "y/o lectura, 1/2, gpt-5.6-luna, 10:30").isEmpty)
        #expect(FileLink.ranges(in: "https://example.com/docs/a.md").isEmpty)
    }
}
