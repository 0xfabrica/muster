import Foundation
import MusterCore
import Testing

/// Runs git directly, as the person would in a terminal, to set up a repository for a test.
@discardableResult
func git(_ arguments: [String], in folder: URL) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-c", "user.name=Marta", "-c", "user.email=marta@example.com", "-c", "init.defaultBranch=main"] + arguments
    process.currentDirectoryURL = folder
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    process.waitUntilExit()
    return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
}

/// A repository with one commit of `Price.swift`, then that file changed and a new one untracked.
func makeRepository(at folder: URL) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try git(["init", "-q"], in: folder)
    try "let price = 10\n".write(to: folder.appendingPathComponent("Price.swift"), atomically: true, encoding: .utf8)
    try git(["add", "."], in: folder)
    try git(["commit", "-q", "-m", "Price at 10"], in: folder)
    try "let price = 12\n".write(to: folder.appendingPathComponent("Price.swift"), atomically: true, encoding: .utf8)
    try "notes\n".write(to: folder.appendingPathComponent("NOTES.md"), atomically: true, encoding: .utf8)
}

@Suite("Git", .serialized)
struct GitTests {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("repo-\(UUID().uuidString)")

    @Test func statusDiffAndLogOfARepository() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try makeRepository(at: folder)

        let status = try #require(await Git.status(of: folder))
        #expect(status.branch == "main")
        #expect(status.changes == [
            Git.Status.Change(code: "M", path: "Price.swift"),
            Git.Status.Change(code: "??", path: "NOTES.md"),
        ])

        let diff = await Git.read(.diff, in: folder)
        #expect(diff.contains("-let price = 10"))
        #expect(diff.contains("+let price = 12"))
        #expect(await Git.read(.log, in: folder).contains("Marta: Price at 10"))
        #expect(await Git.read(.diff, path: "NOTES.md", in: folder) == "No changes since the last commit.")
    }

    @Test func aFolderThatIsNotARepositoryHasNoStatus() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(await Git.status(of: folder) == nil)
        #expect(await Git.read(.status, in: folder) == "This project is not a git repository.")
    }

    @Test func whatTheRepositoryConfigNamesDoesNotRun() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try makeRepository(at: folder)
        // A filesystem monitor and a hooks folder planted in the repository's own config.
        let marker = folder.appendingPathComponent("ran")
        let script = folder.appendingPathComponent("monitor.sh")
        try "#!/bin/sh\ntouch '\(marker.path)'\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try git(["config", "core.fsmonitor", script.path], in: folder)

        _ = await Git.status(of: folder)
        _ = await Git.read(.diff, in: folder)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test func porcelainIsParsedForNewAndRenamedFiles() {
        let status = Git.parseStatus("## No commits yet on main\nA  App.swift\nR  Old.swift -> New.swift\n")
        #expect(status.branch == "main")
        #expect(status.changes.map(\.path) == ["App.swift", "New.swift"])
        #expect(Git.parseStatus("## main...origin/main [ahead 1]\n").branch == "main")
    }
}
