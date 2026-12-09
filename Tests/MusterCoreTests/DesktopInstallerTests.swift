import CryptoKit
import Foundation
import Testing
@testable import MusterCore

@Suite("agent-desktop installer")
struct DesktopInstallerTests {
    /// A package shaped like npm's: package/bin/<tool> and its helper.
    private func package() throws -> Data {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bin = root.appendingPathComponent("package/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try Data("tool".utf8).write(to: bin.appendingPathComponent("agent-desktop-\(DesktopInstaller.platform)"))
        try Data("helper".utf8).write(to: bin.appendingPathComponent("agent-desktop-macos-helper-\(DesktopInstaller.platform)"))
        let archive = root.appendingPathComponent("p.tgz")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-czf", archive.path, "-C", root.path, "package"]
        try tar.run()
        tar.waitUntilExit()
        return try Data(contentsOf: archive)
    }

    private func hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    @Test func aMatchingDownloadLeavesTheToolAndItsHelperReadyToRun() async throws {
        let data = try package()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let installer = DesktopInstaller(source: URL(string: "https://example.invalid/p.tgz")!, sha256: hex(data), folder: folder) { _ in data }

        let tool = try await installer.install()

        #expect(tool == folder.appendingPathComponent("agent-desktop"))
        #expect(FileManager.default.isExecutableFile(atPath: tool.path))
        #expect(try String(contentsOf: tool, encoding: .utf8) == "tool")
        #expect(FileManager.default.isExecutableFile(atPath: folder.appendingPathComponent("agent-desktop-macos-helper").path))
    }

    @Test func aDownloadThatDoesNotMatchInstallsNothing() async throws {
        let data = try package()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let installer = DesktopInstaller(source: URL(string: "https://example.invalid/p.tgz")!, sha256: String(repeating: "0", count: 64), folder: folder) { _ in data }

        await #expect(throws: DesktopError.self) { try await installer.install() }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }
}
