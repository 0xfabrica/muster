import Foundation
#if os(macOS)
import Security
#endif

/// The Keychain's own calls, one item at a time, so the store above them can be tested without
/// touching the person's Keychain.
protocol KeychainItems: Sendable {
    /// The item's bytes, nil when there is no such item. Throws when macOS or the person says no.
    func read(_ account: String) throws -> Data?
    /// Replaces the item's bytes in place, or adds the item. What was there survives a failure.
    func write(_ data: Data, account: String) throws
    /// Removes the item; one that is not there is already removed.
    func delete(_ account: String) throws
    /// The names of every item, without reading what they hold, so nothing is asked.
    func accounts() throws -> [String]
}

#if os(macOS)
struct KeychainError: LocalizedError, Equatable {
    let status: OSStatus

    /// The person closed the password dialog or got it wrong, as opposed to a Keychain that is
    /// locked or busy right now.
    var isRefusal: Bool { status == errSecUserCanceled || status == errSecAuthFailed }

    var errorDescription: String? {
        let reason = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
        return "The Keychain could not be used: \(reason)"
    }
}

struct SystemKeychainItems: KeychainItems {
    let service: String

    private func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    func read(_ account: String) throws -> Data? {
        var item = query(account)
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(item as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainError(status: status) }
        return data
    }

    func write(_ data: Data, account: String) throws {
        var status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query(account)
            item[kSecValueData as String] = data
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    func delete(_ account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }

    func accounts() throws -> [String] {
        let all: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(all as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let found = result as? [[String: Any]] else { throw KeychainError(status: status) }
        return found.compactMap { $0[kSecAttrAccount as String] as? String }
    }
}

/// Muster's secrets in the Keychain. Keys and tokens share one item, because macOS asks for the
/// password once per item whenever a build is new to it (ADR 0072). What the vault holds keeps an
/// item each, read only at the moment it is typed.
///
/// Muster used to keep one item per key. Such an item is copied into the shared one the first time
/// its key is read, and `retireOldItems` deletes it once the copy has been read back.
public final class KeychainSecretStore: SecretStore, @unchecked Sendable {
    static let sharedAccount = "muster.keys"

    private let items: any KeychainItems
    /// Held across a password dialog on purpose: a second reader waits for that answer instead of
    /// raising a dialog of its own.
    private let lock = NSLock()
    /// The shared item as last read. Nil until it has been.
    private var shared: [String: String]?
    /// The person said no to the shared item: asking again for every key would be a row of dialogs.
    private var refused = false

    public convenience init(service: String = "app.muster.Muster") {
        self.init(items: SystemKeychainItems(service: service))
    }

    init(items: any KeychainItems) {
        self.items = items
    }

    /// Passwords, cards and addresses the person saved to be typed in (ADR 0026, 0031, 0035).
    private static func hasItsOwnItem(_ key: String) -> Bool { key.hasPrefix("vault.") }

    public func secret(for key: String) -> String? {
        lock.withLock {
            if Self.hasItsOwnItem(key) { return text(of: key) }
            guard let known = sharedForReading() else { return nil }
            if let value = known[key] { return value }
            guard let old = text(of: key), !old.isEmpty else { return nil }
            // Failing to copy it costs nothing: the old item is still there for the next launch.
            try? change { $0[key] = old }
            return old
        }
    }

    public func setSecret(_ value: String?, for key: String) throws {
        try lock.withLock {
            let value = value.flatMap { $0.isEmpty ? nil : $0 }
            if Self.hasItsOwnItem(key) {
                if let value { try items.write(Data(value.utf8), account: key) } else { try items.delete(key) }
                return
            }
            if let value {
                try change { $0[key] = value }
                // The shared item answers first, so an old one left behind is never read again.
                try? items.delete(key)
            } else {
                // The old item goes first: left behind, it would bring the deleted key back.
                try items.delete(key)
                try change { $0[key] = nil }
            }
        }
    }

    /// Copies in the items of an older Muster that are still apart, and deletes each one only after
    /// its copy has been read back from the Keychain. One that cannot be read or copied stays, and
    /// is tried again at the next launch.
    public func retireOldItems() {
        guard let accounts = try? items.accounts() else { return }
        for key in accounts where key != Self.sharedAccount && !Self.hasItsOwnItem(key) {
            do {
                if try lock.withLock({ try deleteIfCopied(key) }) { continue }
                // Read outside the lock: this may wait on a dialog, and the window may need a key.
                guard let data = try items.read(key) else { continue }
                guard let old = String(data: data, encoding: .utf8) else { continue }
                try lock.withLock {
                    // Changed or removed by the person while the dialog was up: theirs stands.
                    guard try items.accounts().contains(key) else { return }
                    try change { if $0[key] == nil { $0[key] = old } }
                    _ = try deleteIfCopied(key)
                }
            } catch {
                // A no is a no to the rest too, rather than a dialog for each.
                if (error as? KeychainError)?.isRefusal == true { return }
            }
        }
    }

    /// Whether the shared item, read again now, has this key; its old item is then deleted.
    private func deleteIfCopied(_ key: String) throws -> Bool {
        guard try load()[key] != nil else { return false }
        try items.delete(key)
        return true
    }

    private func text(of account: String) -> String? {
        guard let data = try? items.read(account) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func sharedForReading() -> [String: String]? {
        if let shared { return shared }
        if refused { return nil }
        return try? load()
    }

    /// Reads the shared item now. One that cannot be read throws, and is never taken for an empty
    /// one: writing over it would lose every key.
    @discardableResult
    private func load() throws -> [String: String] {
        do {
            let read = try items.read(Self.sharedAccount).map { try JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
            shared = read
            refused = false
            return read
        } catch {
            if (error as? KeychainError)?.isRefusal == true { refused = true }
            throw error
        }
    }

    /// Changes the shared item as it is now, not as it was at launch: another Muster (a release
    /// beside a development build) may have written to it since.
    private func change(_ edit: (inout [String: String]) -> Void) throws {
        let before = try load()
        var after = before
        edit(&after)
        guard after != before else { return }
        try items.write(JSONEncoder().encode(after), account: Self.sharedAccount)
        shared = after
    }
}
#endif
