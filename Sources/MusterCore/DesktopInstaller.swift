import Foundation
#if os(macOS)
import CryptoKit
#endif

/// Fetches `agent-desktop` for the person, so computer use needs no Terminal and no Node. It takes
/// the native binary and its macOS helper out of the package Vercel Labs publishes on npm, one
/// pinned version checked against a pinned SHA-256, and puts them in Muster's own folder.
public struct DesktopInstaller: Sendable {
    public static let version = "1.1.0"
    /// Where its code lives, for anyone who wants to read what runs.
    public static let repository = URL(string: "https://github.com/vercel-labs/agent-desktop")!
    static let source = URL(string: "https://registry.npmjs.org/agent-desktop/-/agent-desktop-1.1.0.tgz")!
    static let sha256 = "5cac67070a6184965d492591b91de5cfcc8d62bb98a72263b20d11f9dff90780"

    /// ~/Library/Application Support/Muster/Tools, searched before anything on the PATH.
    public static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Muster/Tools", isDirectory: true)
    }

    let source: URL
    let sha256: String
    let folder: URL
    let fetch: @Sendable (URL) async throws -> Data

    public init() {
        self.init(source: Self.source, sha256: Self.sha256, folder: Self.folder) { url in
            let (data, response) = try await URLSession.shared.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw DesktopError.failed("npm did not send agent-desktop.") }
            return data
        }
    }

    init(source: URL, sha256: String, folder: URL, fetch: @escaping @Sendable (URL) async throws -> Data) {
        self.source = source
        self.sha256 = sha256
        self.folder = folder
        self.fetch = fetch
    }

    #if arch(arm64)
    static let platform = "darwin-arm64"
    #else
    static let platform = "darwin-x64"
    #endif

    /// Downloads, checks and unpacks. Returns the tool's path.
    @discardableResult
    public func install() async throws -> URL {
        let package = try await fetch(source)
        let digest = SHA256.hash(data: package).map { String(format: "%02x", $0) }.joined()
        guard digest == sha256 else {
            throw DesktopError.failed("The download did not match the expected agent-desktop \(Self.version). Nothing was installed.")
        }
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("muster-agent-desktop-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        let archive = staging.appendingPathComponent("package.tgz")
        try package.write(to: archive)

        let tool = "package/bin/agent-desktop-\(Self.platform)"
        let helper = "package/bin/agent-desktop-macos-helper-\(Self.platform)"
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xzf", archive.path, "-C", staging.path, tool, helper]
        tar.standardError = Pipe()
        try tar.run()
        tar.waitUntilExit()
        guard tar.terminationStatus == 0 else { throw DesktopError.failed("The agent-desktop package did not unpack.") }

        // The tool looks for its helper beside itself, under the name npm would give it.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let installed = folder.appendingPathComponent("agent-desktop")
        for (from, to) in [(tool, installed), (helper, folder.appendingPathComponent("agent-desktop-macos-helper"))] {
            try? FileManager.default.removeItem(at: to)
            try FileManager.default.moveItem(at: staging.appendingPathComponent(from), to: to)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: to.path)
        }
        return installed
    }
}
