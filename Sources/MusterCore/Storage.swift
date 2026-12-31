import Foundation
#if os(macOS)
import Security
#endif

/// The whole app state in one JSON file. Good enough until conversations get big.
public struct StateStore: Sendable {
    public let fileURL: URL
    /// Waits until the disk has it, and lets only this user read it. A server has to know what it promised after
    /// the power goes.
    public var isDurable = false

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// ~/Library/Application Support/Muster/state.json
    public static func standard() -> StateStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return StateStore(fileURL: support.appendingPathComponent("Muster/state.json"))
    }

    /// nil when there is no file yet. A file that exists but does not decode throws,
    /// so the caller never overwrites it with a fresh state by accident.
    public func load() throws -> AppState? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(AppState.self, from: Data(contentsOf: fileURL))
    }

    public func save(_ state: AppState) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try write(encoder.encode(state), to: fileURL)
    }

    private func write(_ data: Data, to file: URL) throws {
        guard isDurable else { return try data.write(to: file, options: .atomic) }
        try DurableFile.write(data, to: file)
    }

    // MARK: Backups

    /// Daily copies beside the file: Backups/state-2026-11-04.json.
    public var backupsURL: URL { fileURL.deletingLastPathComponent().appendingPathComponent("Backups") }

    /// How many days of copies are kept.
    static let keptBackups = 7

    /// The day's copy, once a day; the oldest beyond a week go.
    public func backUp(_ state: AppState, now: Date) throws {
        try FileManager.default.createDirectory(at: backupsURL, withIntermediateDirectories: true)
        let copy = backupsURL.appendingPathComponent("state-\(Self.day(now)).json")
        guard !FileManager.default.fileExists(atPath: copy.path) else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try write(encoder.encode(state), to: copy)
        let copies = try backups()
        for old in copies.dropFirst(Self.keptBackups) { try? FileManager.default.removeItem(at: old) }
    }

    /// When the file does not read: it is set aside (never deleted) and the newest copy that
    /// does read is returned. Nil when no copy reads either.
    public func recover(now: Date) throws -> (state: AppState, from: Date, setAside: URL)? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for copy in try backups() {
            guard let data = try? Data(contentsOf: copy), let state = try? decoder.decode(AppState.self, from: data) else { continue }
            let aside = fileURL.deletingLastPathComponent()
                .appendingPathComponent("state-unreadable-\(Int(now.timeIntervalSince1970)).json")
            try FileManager.default.moveItem(at: fileURL, to: aside)
            let date = (try? copy.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? now
            return (state, date, aside)
        }
        return nil
    }

    /// Newest first; the names sort by day.
    /// Every copy but the newest, for Storage's Clear.
    public func clearOldBackups() {
        for old in ((try? backups()) ?? []).dropFirst() { try? FileManager.default.removeItem(at: old) }
    }

    private func backups() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: backupsURL.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: backupsURL, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("state-") && $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private static func day(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        return format.string(from: date)
    }
}

public protocol SecretStore: Sendable {
    func secret(for key: String) -> String?
    func setSecret(_ value: String?, for key: String) throws
    /// True for stores that answer without asking anyone (an in-memory store in tests or the
    /// snapshot tool). The Keychain can put up a password dialog, so it is read off the main
    /// thread once at launch and never from a view.
    var answersAtOnce: Bool { get }
    /// Brings what an older version stored into today's form. May wait on a password dialog, so it
    /// is called off the main thread, after the keys are in.
    func retireOldItems()
}

extension SecretStore {
    public var answersAtOnce: Bool { false }
    public func retireOldItems() {}
}

/// Writes the state off the main thread, the latest only. A save waits a quarter of a second, so
/// a burst of changes (a reply, its cards, a reaction) is one write; whatever comes in while a
/// write is under way goes in the next. Encoding a large state took milliseconds on the main
/// thread for every change, and grows with every message kept.
public final class StateWriter: @unchecked Sendable {
    static let delay: DispatchTimeInterval = .milliseconds(250)

    private let store: StateStore
    private let queue = DispatchQueue(label: "muster.state-writer", qos: .utility)
    private let lock = NSLock()
    private var pending: (state: AppState, at: Date)?
    private var scheduled = false
    private let failed: @Sendable (Error) -> Void

    public init(store: StateStore, failed: @escaping @Sendable (Error) -> Void) {
        self.store = store
        self.failed = failed
    }

    public func write(_ state: AppState, at date: Date) {
        let schedule = lock.withLock {
            pending = (state, date)
            defer { scheduled = true }
            return !scheduled
        }
        if schedule { queue.asyncAfter(deadline: .now() + Self.delay) { [self] in drain() } }
    }

    /// Writes what is waiting now, before returning: when quitting, and in tests.
    public func flush() {
        queue.sync { drain() }
    }

    private func drain() {
        let next = lock.withLock {
            defer { pending = nil; scheduled = false }
            return pending
        }
        guard let next else { return }
        do {
            try store.save(next.state)
            try? store.backUp(next.state, now: next.at)
        } catch {
            failed(error)
        }
    }
}
